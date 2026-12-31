/*
 * Copyright (c) 2010-2025 OTClient <https://github.com/edubart/otclient>
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */

#include "lightview.h"
#include "map.h"

#include <framework/core/asyncdispatcher.h>
#include <framework/core/eventdispatcher.h>
#include <framework/graphics/drawpoolmanager.h>

namespace
{
    // Stronger lights are not real sources, e.g. the full light the server sends to staff.
    constexpr uint8_t MAX_SHADOWED_INTENSITY = 15;

    constexpr uint8_t FULL_BLOCK = 100;

    // Size of a grid cell while following a line of light, must be divisible by 6.
    constexpr int CELL_UNITS = 6;
}

LightView::LightView(const Size& size) : m_pool(g_drawPool.get(DrawPoolType::LIGHT)) {
    g_mainDispatcher.addEvent([this, size] {
        m_texture = std::make_shared<Texture>(size);
        m_texture->setCached(true);
        m_texture->setSmooth(true);
    });
}

void LightView::resize(const Size& size, const uint16_t tileSize) {
    if (!m_texture || (m_mapSize == size && m_tileSize == tileSize))
        return;

    std::scoped_lock l(m_pool->getMutex());

    m_mapSize = size;
    m_tileSize = tileSize;
    m_pool->setScaleFactor(tileSize / g_gameConfig.getSpriteSize());

    m_lightData.tiles.resize(size.area());
    m_lightData.lights.clear();

    for (auto& pixels : m_pixels)
        pixels.resize(size.area() * 4);

    if (m_texture)
        m_texture->setupSize(m_mapSize);
}

void LightView::addLightSource(const Point& pos, const Light& light, const float brightness)
{
    if (!isDark() || light.intensity == 0) return;

    const auto& cell = m_hasSourceCell ? m_sourceCell : toCell(pos);

    if (!m_lightData.lights.empty()) {
        auto& prevLight = m_lightData.lights.back();
        if (prevLight.pos == pos && prevLight.color == light.color && prevLight.cell == cell && prevLight.floor == m_floorCount) {
            prevLight.intensity = std::max<uint8_t>(prevLight.intensity, light.intensity);
            return;
        }
    }

    size_t hash = pos.hash();
    stdext::hash_combine(hash, light.intensity);
    stdext::hash_combine(hash, light.color);
    if (m_drawShadows) {
        stdext::hash_combine(hash, cell.hash());
        stdext::hash_combine(hash, m_floorCount);
    }

    if (g_drawPool.getOpacity() < 1.f)
        stdext::hash_combine(hash, g_drawPool.getOpacity());

    if (m_pool->getHashController().put(hash)) {
        const float effectiveBrightness = std::min<float>(brightness, g_drawPool.getOpacity());
        m_lightData.lights.emplace_back(pos, light.intensity, light.color, effectiveBrightness, cell, m_floorCount, cell + m_stepOffset, m_stepProgress);
    }
}

void LightView::resetShade(const Point& pos)
{
    const size_t index = (pos.y / m_tileSize) * m_mapSize.width() + (pos.x / m_tileSize);
    if (index >= m_lightData.tiles.size()) return;
    m_lightData.tiles[index] = m_lightData.lights.size();
}

void LightView::beginFloor()
{
    if (m_floors.size() == m_floorCount)
        m_floors.emplace_back();

    auto& floor = m_floors[m_floorCount++];
    floor.cells.assign(m_mapSize.area(), 0);
    floor.empty = true;
}

void LightView::addObstacle(const Point& pos, const uint8_t block)
{
    if (!m_drawShadows || m_floorCount == 0 || pos.x < 0 || pos.y < 0)
        return;

    const auto& cell = toCell(pos);
    if (cell.x >= m_mapSize.width() || cell.y >= m_mapSize.height())
        return;

    const size_t index = cell.y * m_mapSize.width() + cell.x;
    auto& floor = m_floors[m_floorCount - 1];
    if (index >= floor.cells.size())
        return;

    floor.cells[index] = block;
    floor.empty = false;

    stdext::hash_combine(m_wallsHash, m_floorCount);
    stdext::hash_combine(m_wallsHash, index);
    stdext::hash_combine(m_wallsHash, block);
}

bool LightView::isWall(const CellMask& walls, const int x, const int y) const
{
    if (x < 0 || y < 0 || x >= m_mapSize.width() || y >= m_mapSize.height())
        return false;

    const size_t index = y * m_mapSize.width() + x;
    return index < walls.size() && walls[index] >= FULL_BLOCK;
}

// Follows the straight line from the center of a cell to a point of another cell, given as an offset from its center.
// Returns the part of the light that is left there. The two cells themselves never block it.
float LightView::getPassedLight(const CellMask& walls, const Point& from, const Point& to, const Point& offset) const
{
    const int distX = (to.x - from.x) * CELL_UNITS + offset.x;
    const int distY = (to.y - from.y) * CELL_UNITS + offset.y;
    const int stepX = distX > 0 ? 1 : -1;
    const int stepY = distY > 0 ? 1 : -1;
    const int absX = std::abs(distX);
    const int absY = std::abs(distY);

    int x = from.x;
    int y = from.y;

    // distance from the source to the next vertical and horizontal cell border
    int borderX = CELL_UNITS / 2;
    int borderY = CELL_UNITS / 2;
    float light = 1.f;

    while (x != to.x || y != to.y) {
        const int order = borderX * absY - borderY * absX;
        if (order < 0) {
            x += stepX;
            borderX += CELL_UNITS;
        } else if (order > 0) {
            y += stepY;
            borderY += CELL_UNITS;
        } else {
            // exactly through a corner, light does not leak between two walls that touch there
            if (isWall(walls, x + stepX, y) && isWall(walls, x, y + stepY))
                return 0.f;

            x += stepX;
            y += stepY;
            borderX += CELL_UNITS;
            borderY += CELL_UNITS;
        }

        if (x == to.x && y == to.y)
            break;

        if (x < 0 || y < 0 || x >= m_mapSize.width() || y >= m_mapSize.height())
            continue;

        const size_t index = y * m_mapSize.width() + x;
        const uint8_t block = index < walls.size() ? walls[index] : 0;
        if (block >= FULL_BLOCK)
            return 0.f;

        light *= 1.f - block / static_cast<float>(FULL_BLOCK);
    }

    return light;
}

// Part of an open cell that the light reaches, cells at the edge of a shadow are lit partially.
uint8_t LightView::getCoverage(const CellMask& walls, const Point& from, const Point& to) const
{
    constexpr int side = CELL_UNITS / 3;
    static constexpr std::array<Point, 5> MAIN_POINTS{ Point(0, 0), Point(-side, -side), Point(side, -side), Point(-side, side), Point(side, side) };
    static constexpr std::array<Point, 4> EXTRA_POINTS{ Point(0, -side), Point(-side, 0), Point(side, 0), Point(0, side) };

    if (from == to)
        return UINT8_MAX;

    float sum = 0.f;
    float lowest = 1.f;
    float highest = 0.f;
    for (const auto& point : MAIN_POINTS) {
        const float light = getPassedLight(walls, from, to, point);
        sum += light;
        lowest = std::min<float>(lowest, light);
        highest = std::max<float>(highest, light);
    }

    // most cells are lit evenly, only the edges of shadows need more points
    if (highest - lowest < 0.01f)
        return static_cast<uint8_t>(highest * UINT8_MAX);

    for (const auto& point : EXTRA_POINTS)
        sum += getPassedLight(walls, from, to, point);

    return static_cast<uint8_t>(sum * UINT8_MAX / (MAIN_POINTS.size() + EXTRA_POINTS.size()));
}

// Returns how much of each cell the light reaches, or nullptr when nothing stops it.
const LightView::CellMask* LightView::getLitCells(const TileLight& light, const Point& source)
{
    if (!m_drawShadows || light.intensity > MAX_SHADOWED_INTENSITY || light.floor == 0 || light.floor > m_floorCount)
        return nullptr;

    const auto& floor = m_floors[light.floor - 1];
    if (floor.empty)
        return nullptr;

    const uint64_t key = static_cast<uint64_t>(static_cast<uint16_t>(source.x)) << 32
        | static_cast<uint64_t>(static_cast<uint16_t>(source.y)) << 16
        | static_cast<uint64_t>(light.floor & 0xFF) << 8
        | light.intensity;

    const auto [it, inserted] = m_litCells.try_emplace(key);
    auto& lit = it->second;
    if (!inserted)
        return &lit;

    const auto& walls = floor.cells;
    const int width = m_mapSize.width();
    lit.assign(m_mapSize.area(), 0);

    // the light may be drawn up to a tile away from its cell, e.g. while walking
    const int range = light.intensity + 2;
    const int left = std::max<int>(source.x - range, 0);
    const int top = std::max<int>(source.y - range, 0);
    const int right = std::min<int>(source.x + range, width - 1);
    const int bottom = std::min<int>(source.y + range, m_mapSize.height() - 1);

    for (int y = top; y <= bottom; ++y) {
        for (int x = left; x <= right; ++x) {
            const int dx = x - source.x;
            const int dy = y - source.y;
            if (dx * dx + dy * dy <= range * range && !isWall(walls, x, y))
                lit[y * width + x] = getCoverage(walls, source, { x, y });
        }
    }

    // a wall is lit as much as the brightest open cell next to it, otherwise walls seen at an angle would be black
    const auto getOpenCoverage = [&](const int x, const int y) -> uint8_t {
        return x >= left && x <= right && y >= top && y <= bottom && !isWall(walls, x, y) ? lit[y * width + x] : 0;
    };

    for (int y = top; y <= bottom; ++y) {
        for (int x = left; x <= right; ++x) {
            if (!isWall(walls, x, y))
                continue;

            uint8_t coverage = source == Point(x, y) ? UINT8_MAX : 0;
            for (int dy = -1; dy <= 1; ++dy) {
                for (int dx = -1; dx <= 1; ++dx)
                    coverage = std::max<uint8_t>(coverage, getOpenCoverage(x + dx, y + dy));
            }

            lit[y * width + x] = coverage;
        }
    }

    return &lit;
}

void LightView::draw(const Rect& dest, const Rect& src)
{
    static bool pixelUpdated = false;

    m_pool->getHashController().put(src.hash());
    m_pool->getHashController().put(m_globalLightColor.hash());

    // walls only matter while there is a light to stop
    if (m_drawShadows && !m_lightData.lights.empty())
        m_pool->getHashController().put(m_wallsHash);

    if (m_pool->getHashController().wasModified()) {
        updatePixels();
        std::scoped_lock l(m_pool->getMutex());
        m_pixels[0].swap(m_pixels[1]);
        pixelUpdated = true;
    }
    m_pool->getHashController().reset();

    g_drawPool.addAction([=, this] {
        if (pixelUpdated) {
            m_texture->updatePixels(m_pixels[1].data());
            pixelUpdated = false;
        }

        updateCoords(dest, src);

        g_painter->setCompositionMode(CompositionMode::MULTIPLY);
        g_painter->resetTransformMatrix();
        g_painter->resetColor();
        g_painter->setTexture(m_texture);
        g_painter->drawCoords(m_coords);
    });
}

void LightView::updateCoords(const Rect& dest, const Rect& src) {
    if (m_dest == dest && m_src == src)
        return;

    const auto& offset = src.topLeft();
    const auto& size = src.size();

    m_dest = dest;
    m_src = src;

    m_coords.clear();
    m_coords.addRect(RectF(m_dest.left(), m_dest.top(), m_dest.width(), m_dest.height()),
               RectF(static_cast<float>(offset.x) / m_tileSize, static_cast<float>(offset.y) / m_tileSize,
                     static_cast<float>(size.width()) / m_tileSize, static_cast<float>(size.height()) / m_tileSize));
}

void LightView::updatePixels()
{
    if (m_litCellsHash != m_wallsHash || m_litCellsSize != m_mapSize) {
        m_litCellsHash = m_wallsHash;
        m_litCellsSize = m_mapSize;
        m_litCells.clear();
    }

    m_lightMasks.clear();
    for (const auto& light : m_lightData.lights)
        m_lightMasks.push_back({ getLitCells(light, light.cell), light.progress < 1.f ? getLitCells(light, light.previousCell) : nullptr, light.progress });

    const auto lightSize = m_lightData.lights.size();
    const auto mapWidth = m_mapSize.width();
    const auto mapHeight = m_mapSize.height();
    const auto tileCenterOffset = m_tileSize / 2;
    const auto invTileSize = 1.0f / m_tileSize;

    auto* pixelData = m_pixels[0].data();

    for (int y = 0; y < mapHeight; ++y) {
        for (int x = 0; x < mapWidth; ++x) {
            const auto centerX = x * m_tileSize + tileCenterOffset;
            const auto centerY = y * m_tileSize + tileCenterOffset;
            const auto index = y * mapWidth + x;

            auto r = m_globalLightColor.r();
            auto g = m_globalLightColor.g();
            auto b = m_globalLightColor.b();

            for (auto i = m_lightData.tiles[index]; i < lightSize; ++i) {
                const float coverage = m_lightMasks[i].getCoverage(index);
                if (coverage <= 0.f) continue;

                const auto& light = m_lightData.lights[i];

                const auto dx = centerX - light.pos.x;
                const auto dy = centerY - light.pos.y;
                const auto distanceSq = dx * dx + dy * dy;

                const auto lightRadiusSq = (light.intensity * m_tileSize) * (light.intensity * m_tileSize);
                if (distanceSq > lightRadiusSq) continue;

                const auto distanceNorm = std::sqrt(distanceSq) * invTileSize;
                float intensity = (-distanceNorm + light.intensity) * 0.2f;
                if (intensity < 0.01f) continue;

                intensity = std::min<float>(intensity, 1.0f) * coverage;

                const auto& lightColor = Color::from8bit(light.color) * intensity;

                r = std::max<int>(r, lightColor.r());
                g = std::max<int>(g, lightColor.g());
                b = std::max<int>(b, lightColor.b());
            }

            const auto colorIndex = index * 4;

            pixelData[colorIndex] = r;
            pixelData[colorIndex + 1] = g;
            pixelData[colorIndex + 2] = b;
            pixelData[colorIndex + 3] = 255;
        }
    }
}
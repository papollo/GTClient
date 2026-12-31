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

#pragma once

#include "declarations.h"
#include "thingtype.h"
#include <framework/graphics/declarations.h>
#include <framework/graphics/framebuffer.h>

#include <atomic>
#include <unordered_map>

class LightView final : public LuaObject
{
public:
    LightView(const Size& size);
    ~LightView() override { m_texture = nullptr; }

    void resize(const Size& size, uint16_t tileSize);
    void draw(const Rect& dest, const Rect& src);

    void addLightSource(const Point& pos, const Light& light, float brightness = 1.f);
    void resetShade(const Point& pos);

    // Obstacles stop the lights of their own floor, so every floor has its own set of them.
    // They stop the given percent of light, one that stops all of it is treated as a wall.
    void beginFloor();
    void addObstacle(const Point& pos, uint8_t block);

    // Grid cell the next lights shine from. Without it the cell is taken from the light position.
    void setSourceCell(const Point& cell) { m_sourceCell = cell; m_hasSourceCell = true; }
    void resetSourceCell() { m_hasSourceCell = false; }

    // While the source walks its shadows blend from the cell it leaves, at the given offset, to its source cell.
    void setSourceStep(const Point& previousCellOffset, const float progress) { m_stepOffset = previousCellOffset; m_stepProgress = progress; }
    void resetSourceStep() { m_stepOffset = {}; m_stepProgress = 1.f; }
    Point toCell(const Point& pos) const { return { pos.x / m_tileSize, pos.y / m_tileSize }; }

    void setShadows(const bool v) { m_shadows = v; }
    bool hasShadows() const { return m_shadows; }

    void setGlobalLight(const Light& light)
    {
        std::scoped_lock l(m_pool->getMutex());
        m_isDark = light.intensity < 250;
        m_globalLightColor = Color::from8bit(light.color, light.intensity / static_cast<float>(UINT8_MAX));
    }

    bool isDark() const { return m_isDark; }
    bool isEnabled() const { return m_pool->isEnabled(); }
    void setEnabled(const bool v) { m_pool->setEnable(v); }
    void clear() {
        m_lightData.lights.clear();
        m_lightData.tiles.assign(m_mapSize.area(), {});
        m_floorCount = 0;
        m_wallsHash = 0;
        m_hasSourceCell = false;
        resetSourceStep();
        m_drawShadows = m_shadows;
    }

private:
    struct TileLight : Light
    {
        Point pos;
        float brightness{ 1.f };
        Point cell;
        size_t floor{ 0 };
        Point previousCell;
        float progress{ 1.f };

        TileLight(const Point& pos, const uint8_t intensity, const uint8_t color, const float brightness, const Point& cell, const size_t floor, const Point& previousCell, const float progress) :
            Light(intensity, color), pos(pos), brightness(brightness), cell(cell), floor(floor), previousCell(previousCell), progress(progress) {}
    };

    // One byte per grid cell.
    using CellMask = std::vector<uint8_t>;

    struct LightMask
    {
        const CellMask* current{ nullptr };
        const CellMask* previous{ nullptr };
        float progress{ 1.f };

        float getCoverage(const size_t index) const
        {
            if (!current)
                return 1.f;

            float coverage = (*current)[index];
            if (previous)
                coverage = (*previous)[index] * (1.f - progress) + coverage * progress;
            return coverage / UINT8_MAX;
        }
    };

    struct FloorWalls
    {
        CellMask cells;
        bool empty{ true };
    };

    struct LightData
    {
        std::vector<size_t> tiles;
        std::vector<TileLight> lights;
    };

    void updateCoords(const Rect& dest, const Rect& src);
    void updatePixels();

    bool isWall(const CellMask& walls, int x, int y) const;
    float getPassedLight(const CellMask& walls, const Point& from, const Point& to, const Point& offset) const;
    uint8_t getCoverage(const CellMask& walls, const Point& from, const Point& to) const;
    const CellMask* getLitCells(const TileLight& light, const Point& source);

    std::atomic_bool m_shadows{ true };
    bool m_drawShadows{ true };

    Point m_sourceCell;
    bool m_hasSourceCell{ false };
    Point m_stepOffset;
    float m_stepProgress{ 1.f };

    std::vector<FloorWalls> m_floors;
    size_t m_floorCount{ 0 };
    size_t m_wallsHash{ 0 };

    // Lit cells per light, kept until a wall in view changes.
    std::unordered_map<uint64_t, CellMask> m_litCells;
    size_t m_litCellsHash{ 0 };
    Size m_litCellsSize;
    std::vector<LightMask> m_lightMasks;

    bool m_isDark{ false };

    Size m_mapSize;
    uint16_t m_tileSize{ 32 };
    Color m_globalLightColor{ Color::white };

    DrawPool* m_pool{ nullptr };

    Rect m_dest, m_src;
    CoordsBuffer m_coords;
    TexturePtr m_texture;
    LightData m_lightData;
    std::array<std::vector<uint8_t>, 2> m_pixels;
};

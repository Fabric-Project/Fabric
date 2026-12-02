/// Metal implementation of ParticleTrailHistory. Pass boundaries synchronize hash construction,
/// existing histories, births, packed ranges, and immutable output.
extension ParticleTrailHistory {
    private static let parameters = """
        constant TrailUniforms &u [[buffer(0)]],
        device const uchar *inputPositions [[buffer(1)]],
        device const uchar *inputIDs [[buffer(2)]],
        device const uchar *inputColors [[buffer(3)]],
        device const uchar *inputSizes [[buffer(4)]],
        device const uint *liveCount [[buffer(5)]],
        device atomic_uint *keys [[buffer(6)]],
        device atomic_uint *sourceIndices [[buffer(7)]],
        device uint *matched [[buffer(8)]],
        device uint *freeSlots [[buffer(9)]],
        device atomic_uint *freeCount [[buffer(10)]],
        device TrailHistory *histories [[buffer(11)]],
        device TrailSample *samples [[buffer(12)]],
        device uint4 *strips [[buffer(13)]],
        device float4 *positions [[buffer(14)]],
        device float4 *colors [[buffer(15)]],
        device float *sizes [[buffer(16)]],
        device float *ages [[buffer(17)]],
        device float *progress [[buffer(18)]],
        device int *ids [[buffer(19)]],
        device uint *indices [[buffer(20)]],
        device uint *arguments [[buffer(21)]],
        uint elementIndex [[thread_position_in_grid]]
    """

    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct TrailUniforms {
        uint inputCount, hashCapacity, particleCapacity, maximumSamples;
        uint hasGPUCount, record, removeMissing, reserved;
        float time, lifetime, minimumDistance, padding;
        uint4 positionLayout, idLayout, colorLayout, sizeLayout;
    };
    struct TrailHistory { uint key, head, count, occupied; };
    struct TrailSample { float4 positionTime, color, sizePadding; };
    constant uint noParticle = 0xffffffffu;

    inline uint trailHash(uint value) {
        value ^= value >> 16; value *= 0x7feb352du;
        value ^= value >> 15; value *= 0x846ca68bu;
        return value ^ (value >> 16);
    }
    inline float trailComponent(device const uchar *data, uint4 layout, uint index, uint component) {
        device const uchar *value = data + layout.x + index * layout.y;
        return layout.z == 1 ? float(((device const half *)value)[component]) : ((device const float *)value)[component];
    }
    inline float3 trailPosition(device const uchar *data, uint4 layout, uint index) {
        return float3(trailComponent(data, layout, index, 0), trailComponent(data, layout, index, 1), trailComponent(data, layout, index, 2));
    }
    inline uint trailID(device const uchar *data, uint4 layout, uint index) {
        device const uchar *value = data + layout.x + index * layout.y;
        if (layout.z == 2) { const int key = *(device const int *)value; return key >= 0 ? uint(key) : noParticle; }
        if (layout.z == 3) { const uint key = *(device const uint *)value; return key <= 0x7fffffffu ? key : noParticle; }
        const float key = *(device const float *)value;
        return isfinite(key) && key >= 0.0 && key <= 16777216.0 && floor(key) == key ? uint(key) : noParticle;
    }
    inline uint trailFind(uint key, device atomic_uint *keys, uint capacity) {
        uint slot = trailHash(key) & (capacity - 1);
        for (uint attempt = 0; attempt < capacity; ++attempt) {
            const uint candidate = atomic_load_explicit(keys + slot, memory_order_relaxed);
            if (candidate == key) { return slot; }
            if (candidate == noParticle) { return noParticle; }
            slot = (slot + 1) & (capacity - 1);
        }
        return noParticle;
    }
    inline void trailAppend(uint slot, uint source, constant TrailUniforms &u,
                            device TrailHistory *histories, device TrailSample *samples,
                            device const uchar *inputPositions, device const uchar *inputColors, device const uchar *inputSizes) {
        TrailHistory history = histories[slot];
        const float3 position = trailPosition(inputPositions, u.positionLayout, source);
        if (!all(isfinite(position)) || u.lifetime <= 0.0) { return; }
        if (history.count > 0) {
            const uint last = slot * u.maximumSamples + (history.head + history.count - 1) % u.maximumSamples;
            if (distance(position, samples[last].positionTime.xyz) < u.minimumDistance) { return; }
        }
        if (history.count == u.maximumSamples) {
            history.head = (history.head + 1) % u.maximumSamples;
            --history.count;
        }
        const uint destination = slot * u.maximumSamples + (history.head + history.count) % u.maximumSamples;
        TrailSample sample;
        sample.positionTime = float4(position, u.time);
        sample.color = u.colorLayout.w == 0 ? float4(1.0) : float4(
            trailComponent(inputColors, u.colorLayout, source, 0), trailComponent(inputColors, u.colorLayout, source, 1),
            trailComponent(inputColors, u.colorLayout, source, 2), trailComponent(inputColors, u.colorLayout, source, 3));
        sample.sizePadding = float4(u.sizeLayout.w == 0 ? 1.0 : trailComponent(inputSizes, u.sizeLayout, source, 0), 0, 0, 0);
        samples[destination] = sample;
        ++history.count;
        histories[slot] = history;
    }

    kernel void trailMatch(\(parameters)) {
        const uint count = u.hasGPUCount ? min(liveCount[0], u.inputCount) : u.inputCount;
        if (elementIndex >= count || u.idLayout.w == 0) { return; }
        const uint key = trailID(inputIDs, u.idLayout, elementIndex);
        if (key == noParticle) { return; }
        uint slot = trailHash(key) & (u.hashCapacity - 1);
        for (uint attempt = 0; attempt < u.hashCapacity; ++attempt) {
            uint expected = noParticle;
            if (atomic_compare_exchange_weak_explicit(keys + slot, &expected, key, memory_order_relaxed, memory_order_relaxed) || expected == key) {
                atomic_fetch_min_explicit(sourceIndices + slot, elementIndex, memory_order_relaxed);
                return;
            }
            // A weak CAS may fail spuriously while the slot is empty: retry that slot.
            if (expected != noParticle) { slot = (slot + 1) & (u.hashCapacity - 1); }
        }
    }

    kernel void trailUpdate(\(parameters)) {
        if (elementIndex >= u.particleCapacity) { return; }
        TrailHistory history = histories[elementIndex];
        if (history.occupied != 0) {
            const uint hashSlot = trailFind(history.key, keys, u.hashCapacity);
            const bool present = hashSlot != noParticle;
            if (present) { matched[hashSlot] = 1; }
            while (history.count > 0 && u.time - samples[elementIndex * u.maximumSamples + history.head].positionTime.w >= u.lifetime) {
                history.head = (history.head + 1) % u.maximumSamples;
                --history.count;
            }
            if (!present && u.removeMissing != 0) { history.count = 0; }
            histories[elementIndex] = history;
            if (present && u.record != 0) {
                trailAppend(elementIndex, atomic_load_explicit(sourceIndices + hashSlot, memory_order_relaxed), u,
                            histories, samples, inputPositions, inputColors, inputSizes);
            }
        }
        if (histories[elementIndex].count == 0) {
            histories[elementIndex].occupied = 0;
            freeSlots[atomic_fetch_add_explicit(freeCount, 1u, memory_order_relaxed)] = elementIndex;
        }
    }

    kernel void trailSpawn(\(parameters)) {
        if (elementIndex >= u.hashCapacity || u.record == 0 || u.lifetime <= 0.0 || matched[elementIndex] != 0) { return; }
        const uint key = atomic_load_explicit(keys + elementIndex, memory_order_relaxed);
        if (key == noParticle) { return; }
        const uint source = atomic_load_explicit(sourceIndices + elementIndex, memory_order_relaxed);
        if (!all(isfinite(trailPosition(inputPositions, u.positionLayout, source)))) { return; }
        uint available = atomic_load_explicit(freeCount, memory_order_relaxed);
        while (available > 0) {
            if (atomic_compare_exchange_weak_explicit(freeCount, &available, available - 1, memory_order_relaxed, memory_order_relaxed)) {
                const uint slot = freeSlots[available - 1];
                histories[slot] = TrailHistory{key, 0, 0, 1};
                trailAppend(slot, source, u, histories, samples, inputPositions, inputColors, inputSizes);
                return;
            }
        }
    }

    // Bounded by Maximum Particles (4096), not the number of samples or input particles.
    kernel void trailRanges(\(parameters)) {
        if (elementIndex != 0) { return; }
        uint offset = 0;
        for (uint slot = 0; slot < u.particleCapacity; ++slot) {
            const uint count = histories[slot].count;
            strips[slot] = uint4(offset, count, 0, 0);
            offset += count;
        }
        arguments[0] = offset; arguments[1] = 1; arguments[2] = 0; arguments[3] = 0;
    }

    kernel void trailPublish(\(parameters)) {
        const uint slot = elementIndex / (u.maximumSamples + 1);
        const uint sampleIndex = elementIndex % (u.maximumSamples + 1);
        if (slot >= u.particleCapacity) { return; }
        const uint4 strip = strips[slot];
        indices[elementIndex] = sampleIndex < strip.y ? strip.x + sampleIndex : noParticle;
        if (sampleIndex >= strip.y) { return; }
        const TrailHistory history = histories[slot];
        const TrailSample sample = samples[slot * u.maximumSamples + (history.head + sampleIndex) % u.maximumSamples];
        const uint destination = strip.x + sampleIndex;
        positions[destination] = float4(sample.positionTime.xyz, 1);
        colors[destination] = sample.color;
        sizes[destination] = sample.sizePadding.x;
        ages[destination] = max(u.time - sample.positionTime.w, 0.0);
        progress[destination] = strip.y > 1 ? float(sampleIndex) / float(strip.y - 1) : 0.0;
        ids[destination] = int(history.key);
    }
    """
}

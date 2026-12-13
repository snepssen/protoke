// Grid indices are pairs of little-endian u16 values. 0–255 are constant
// alpha. 256–65534 address the resident dictionary. 65535 escapes to the
// sorted (grid index, inline block index) table.
@group(0) @binding(0) var<storage, read> stream: array<u32>;
@group(0) @binding(1) var<storage, read> dictionary: array<u32>;
@group(0) @binding(2) var<storage, read_write> coverage: array<u32>;

@compute @workgroup_size(32)
fn decode(@builtin(global_invocation_id) id: vec3u) {
    let descriptor = 4u + id.y * 5u;
    let first = stream[descriptor];
    let columns = stream[descriptor + 1u];
    let rows = stream[descriptor + 2u];
    let offset = stream[descriptor + 3u];
    let stride = stream[descriptor + 4u];
    if id.x >= columns * rows { return; }
    let position = first + id.x;
    let packed = stream[stream[0] + position / 2u];
    let code = (packed >> ((position % 2u) * 16u)) & 65535u;
    var inline_offset = 0u;
    if code == 65535u {
        var lo = 0u;
        var hi = stream[2];
        loop {
            if lo >= hi { break; }
            let mid = (lo + hi) / 2u;
            let pair = stream[1] + mid * 2u;
            if stream[pair] < position { lo = mid + 1u; }
            else { hi = mid; }
        }
        inline_offset = stream[3] + stream[stream[1] + lo * 2u + 1u] * 16u;
    }
    let origin = offset + (id.x % columns) * 2u + (id.x / columns) * 8u * stride;
    for (var y = 0u; y < 8u; y++) {
        for (var x = 0u; x < 2u; x++) {
            var word = code * 0x01010101u;
            if code == 65535u { word = stream[inline_offset + 2u * y + x]; }
            else if code >= 256u { word = dictionary[(code - 256u) * 16u + 2u * y + x]; }
            coverage[origin + y * stride + x] = word;
        }
    }
}

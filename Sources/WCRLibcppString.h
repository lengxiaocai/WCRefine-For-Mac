#pragma once

#include <cstddef>
#include <cstdint>
#include <cstring>

struct WCRLibcppStringView {
    const char *data = nullptr;
    size_t length = 0;
    bool isLong = false;
    bool valid = false;
};

/// Inspects a libc++ std::string object without calling into it.
/// macOS libc++ uses the legacy layout on x86_64 and the alternate layout on
/// arm64, so the long/short flag and inline data offsets differ by architecture.
inline WCRLibcppStringView WCRInspectLibcppString(const uint8_t *bytes) {
    if (!bytes) return {};
#if defined(__x86_64__)
    // Legacy layout:
    //   short: byte 0 = size << 1, data starts at byte 1 (up to 22 bytes)
    //   long:  offset 0 = capacity | 1, offset 8 = size, offset 16 = data pointer
    if ((bytes[0] & 0x01u) == 0) {
        const size_t length = bytes[0] >> 1;
        if (length > 22) return {};
        return {reinterpret_cast<const char *>(bytes + 1), length, false, true};
    }
    uint64_t length = 0;
    const char *data = nullptr;
    memcpy(&length, bytes + 8, sizeof(length));
    memcpy(&data, bytes + 16, sizeof(data));
    if (length > (1ULL << 31) || (length > 0 && !data)) return {};
    return {data, static_cast<size_t>(length), true, true};
#else
    // Alternate layout:
    //   short: data starts at byte 0 (up to 22 bytes), byte 23 = size | long flag (MSB)
    //   long:  offset 0 = data pointer, offset 8 = size, offset 16 = capacity | long flag
    const int8_t flag = static_cast<int8_t>(bytes[23]);
    if (flag >= 0) {
        const size_t length = static_cast<uint8_t>(flag) & 0x7Fu;
        if (length > 22) return {};
        return {reinterpret_cast<const char *>(bytes), length, false, true};
    }
    const char *data = nullptr;
    uint64_t rawLength = 0;
    memcpy(&data, bytes, sizeof(data));
    memcpy(&rawLength, bytes + 8, sizeof(rawLength));
    const size_t length = static_cast<size_t>(rawLength & 0x7FFFFFFFFFFFFFFFULL);
    if (length > (1ULL << 31) || (length > 0 && !data)) return {};
    return {data, length, true, true};
#endif
}

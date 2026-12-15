#ifndef OMP_HAND_H
#define OMP_HAND_H

#include "Util.h"
#include "Constants.h"
#include <array>
#include <memory>
#include <cstdint>
#include <cassert>
#if OMP_SSE2
    #include <xmmintrin.h>
    #include <emmintrin.h>
    #if OMP_SSE4
        #include <smmintrin.h>
    #endif
#endif

namespace omp {

struct Hand
{
    Hand()
    {
        #if OMP_SSE2
        omp_assert((uintptr_t)&mData % sizeof(__m128i) == 0);
        #endif
    }

    Hand(const Hand& other)
    {
        #if OMP_SSE2
        omp_assert((uintptr_t)&mData % sizeof(__m128i) == 0);
        #endif
        *this = other;
    }

    Hand(unsigned cardIdx)
    {
        #if OMP_SSE2
        omp_assert((uintptr_t)&mData % sizeof(__m128i) == 0);
        #endif
        omp_assert(cardIdx < CARD_COUNT);
        *this = CARDS[cardIdx];
    }

    Hand(std::array<uint8_t,2> holeCards)
    {
        #if OMP_SSE2
        omp_assert((uintptr_t)&mData % sizeof(__m128i) == 0);
        #endif
        omp_assert(holeCards[0] < CARD_COUNT && holeCards[1] < CARD_COUNT);
        *this = CARDS[holeCards[0]] + CARDS[holeCards[1]];
    }

    Hand operator+(const Hand& hand2) const
    {
        Hand ret = *this;
        ret += hand2;
        return ret;
    }

    Hand& operator+=(const Hand& hand2)
    {
        omp_assert(!(mask() & hand2.mask()));
        #if OMP_SSE2
        mData = _mm_add_epi32(mData, hand2.mData);
        #else
        mKey += hand2.mKey;
        mMask |= hand2.mMask;
        #endif
        return *this;
    }

    Hand operator-(const Hand& hand2) const
    {
        Hand ret = *this;
        ret -= hand2;
        return ret;
    }

    Hand& operator-=(const Hand& hand2)
    {
        omp_assert((mask() & hand2.mask()) == hand2.mask());
        #if OMP_SSE2
        mData = _mm_sub_epi32(mData, hand2.mData);
        #else
        mKey -= hand2.mKey;
        mMask -= hand2.mMask;
        #endif
        return *this;
    }

    bool operator==(const Hand& hand2) const
    {
        return mask() == hand2.mask() && key() == hand2.key();
    }

    static Hand empty()
    {
        return EMPTY;
    }

    unsigned suitCount(unsigned suit) const
    {
        return (counters() >> (4 * suit + (SUITS_SHIFT - 32)) & 0xf) - 3;
    }

    unsigned count() const
    {
        return (counters() >> (CARD_COUNT_SHIFT - 32)) & 0xf;
    }

    bool hasFlush() const
    {

        #if OMP_SSE4 && !OMP_X64
        const __m128i fcmask = _mm_set_epi32(0, 0, FLUSH_CHECK_MASK32, 0);
        return !_mm_testz_si128(mData, fcmask);
        #else
        return !!(key() & FLUSH_CHECK_MASK64);
        #endif
    }

    uint32_t rankKey() const
    {
        #if OMP_SSE4 && !OMP_X64
        return _mm_extract_epi32(mData, 0);
        #else
        return (uint32_t)key();
        #endif
    }

    uint16_t flushKey() const
    {
        unsigned flushCheckBits = counters() & FLUSH_CHECK_MASK32;
        unsigned shift = countLeadingZeros(flushCheckBits) << 2;
        #if OMP_SSE2
        return _mm_extract_epi16(_mm_srli_epi64(mData, shift), 4);
        #else
        return mMask >> shift;
        #endif
    }

private:
    static Hand CARDS[CARD_COUNT];
    static const Hand EMPTY;
    static const unsigned CARD_COUNT_SHIFT = 32;
    static const unsigned SUITS_SHIFT = 48;
    static const uint64_t FLUSH_CHECK_MASK64 = 0x8888ull << SUITS_SHIFT;
    static const uint32_t FLUSH_CHECK_MASK32 = 0x8888ull << (SUITS_SHIFT - 32);

    uint32_t counters() const
    {
        #if OMP_SSE4
        return _mm_extract_epi32(mData, 1);
        #else
        return key() >> 32;
        #endif
    }

    uint64_t key() const
    {
        #if OMP_SSE2 && OMP_X64
        return _mm_cvtsi128_si64(mData);
        #elif OMP_SSE2
        uint64_t ret;
        _mm_storel_pi((__m64*)&ret, *(__m128*)&mData);
        return ret;
        #else
        return mKey;
        #endif
    }

    uint64_t mask() const
    {
        #if OMP_SSE4 && OMP_X64
        return _mm_extract_epi64(mData, 1);
        #elif OMP_SSE2
        uint64_t ret;
        _mm_storeh_pi((__m64*)&ret, *(__m128*)&mData);
        return ret;
        #else
        return mMask;
        #endif
    }

    Hand(uint64_t key, uint64_t mask)
    {
        #if OMP_SSE2
        omp_assert((uintptr_t)this % sizeof(Hand) == 0);
        union {
            uint64_t a[2];
            __m128i b;
        };
        a[0] = key;
        a[1] = mask;
        mData = b;
        #else
        mKey = key;
        mMask = mask;
        #endif
    }

    #if OMP_SSE2
    __m128i mData;
    #else
    uint64_t mKey;
    uint64_t mMask;
    #endif

    friend class HandEvaluator;
};

}

OMP_ALIGNED_STD_ALLOCATOR(omp::Hand)

#endif

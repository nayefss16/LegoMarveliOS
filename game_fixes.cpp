// LEGO Marvel Super Heroes: game-specific host hooks for iOS thermal, pacing, and
// True Fullscreen (HOR+ ultrawide, non-stretched) support.
//
// Target binary: default.xex (Marvel.master.pe)
// Title ID: 57520835, Media ID: 2B718CEF, Version: 0.0.0.2
// SHA-256: 45b33d741d4aeada130f3896e629183e80c5e3a2def9dfdfe7a08825e51d851a

#include "legomarvel_pch.h"

#include <pthread.h>
#include <sched.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <bit>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdlib>

#include <rex/logging/log_category.h>

namespace {
using Clock = std::chrono::steady_clock;

constexpr uint32_t kAspect16x9Addr = 0x8201786C;  // 0x82010000 + 30828 in .rdata
constexpr float kDefault16x9 = 16.0f / 9.0f;      // 1.7777778f (0x3FE38E39)

std::atomic<bool> g_true_fullscreen{true};
std::atomic<float> g_screen_aspect{kDefault16x9};
std::atomic<uint32_t> g_last_written_bits{0};
std::atomic<bool> g_aspect_unlocked{false};

int64_t NowMs() {
  return Clock::now().time_since_epoch() / std::chrono::milliseconds(1);
}

float ActiveAspectRatio() {
  if (!g_true_fullscreen.load(std::memory_order_relaxed)) {
    return kDefault16x9;
  }
  const float aspect = g_screen_aspect.load(std::memory_order_relaxed);
  if (!std::isfinite(aspect) || aspect < 1.2f || aspect > 3.5f) {
    return kDefault16x9;
  }
  return aspect;
}

void SyncGuestAspectConstant(u8* base) {
  if (!base) {
    return;
  }
  const float desired = ActiveAspectRatio();
  const uint32_t desired_bits = std::bit_cast<uint32_t>(desired);
  if (g_last_written_bits.load(std::memory_order_relaxed) == desired_bits) {
    return;
  }

  const uint32_t current_bits = REX_LOAD_U32(kAspect16x9Addr);
  const float current_val = std::bit_cast<float>(current_bits);
  // Sanity-check the slot before touching it so we never clobber unexpected data.
  const bool looks_valid =
      std::fabs(current_val - kDefault16x9) < 0.01f ||
      (g_last_written_bits.load(std::memory_order_relaxed) == current_bits);
  if (!looks_valid) {
    return;
  }

  if (!g_aspect_unlocked.load(std::memory_order_relaxed)) {
    const long page_size = sysconf(_SC_PAGESIZE);
    if (page_size > 0) {
      const uintptr_t addr = reinterpret_cast<uintptr_t>(base + kAspect16x9Addr);
      void* page = reinterpret_cast<void*>(addr & ~static_cast<uintptr_t>(page_size - 1));
      mprotect(page, static_cast<size_t>(page_size), PROT_READ | PROT_WRITE);
    }
    g_aspect_unlocked.store(true, std::memory_order_relaxed);
  }

  REX_STORE_U32(kAspect16x9Addr, desired_bits);
  g_last_written_bits.store(desired_bits, std::memory_order_relaxed);
  REXLOG_INFO("TrueFullscreen: guest 3D aspect ratio set to {:.4f} (enabled={})", desired,
              g_true_fullscreen.load(std::memory_order_relaxed));
}

void MarkFrameThread(const char* role) {
#if defined(__APPLE__)
  thread_local bool marked = false;
  if (marked) {
    return;
  }
  marked = true;
  const char* setting = std::getenv("LEGOMARVEL_THREAD_QOS");
  if (setting && *setting == '0') {
    return;
  }
  const int rc = pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
  REXLOG_INFO("LEGO Marvel thread '{}': {}", role, rc == 0 ? "marked user-interactive" : "refused");
#else
  (void)role;
#endif
}
}  // namespace

// Called from iOS GameOverlay when screen size changes or user switches Fit / Wide / Fill.
extern "C" void LegoMarvelSetTrueFullscreen(bool enabled, float screen_aspect) {
  if (std::isfinite(screen_aspect) && screen_aspect >= 1.2f && screen_aspect <= 3.5f) {
    g_screen_aspect.store(screen_aspect, std::memory_order_relaxed);
  }
  g_true_fullscreen.store(enabled, std::memory_order_relaxed);
  // Force next guest sync to write the new aspect ratio immediately.
  g_last_written_bits.store(0, std::memory_order_relaxed);
}

// 1. NuGetScreenAspectRatio (legomarvel_recomp.29.cpp: sub_82575940).
// Returns the active screen aspect ratio in f1 (1.7778 in 16:9 mode, or exact iPhone screen
// ratio in True Fullscreen HOR+ mode so nothing looks stretched).
REX_EXTERN(__imp__sub_82575940);
REX_HOOK_RAW(sub_82575940) {
  SyncGuestAspectConstant(base);
  __imp__sub_82575940(ctx, base);
  if (g_true_fullscreen.load(std::memory_order_relaxed)) {
    ctx.f1.f64 = static_cast<double>(ActiveAspectRatio());
  }
}

// 2. NuCameraUpdateAspect (legomarvel_recomp.85.cpp: sub_825334C8).
// Computes the 3D camera horizontal projection scale from the aspect ratio at 0x8201786C.
REX_EXTERN(__imp__sub_825334C8);
REX_HOOK_RAW(sub_825334C8) {
  SyncGuestAspectConstant(base);
  __imp__sub_825334C8(ctx, base);
}

// 3. XDK Direct3D GPU spin-wait loop (legomarvel_recomp.119.cpp: sub_83092890).
// Prevents 100% CPU spin & thermal throttling while keeping 120 FPS pacing crisp.
REX_EXTERN(__imp__sub_83092890);
REX_HOOK_RAW(sub_83092890) {
  thread_local Clock::time_point started, last_check;
  const auto now = Clock::now();
  if (now - last_check > std::chrono::microseconds(50)) {
    started = now;
  }
  __imp__sub_83092890(ctx, base);
  if (ctx.r3.u32 != 0) {
    if (now - started < std::chrono::microseconds(500)) {
      sched_yield();
    } else {
      const timespec pause = {0, 50000};
      nanosleep(&pause, nullptr);
    }
  }
  last_check = Clock::now();
}

// 4. XInputGetState wrapper (legomarvel_recomp.102.cpp: sub_8308A700 -> XamInputGetState).
// Caches disconnected controller slots (players 2-4) for 500 ms to cut UI thread overhead.
REX_EXTERN(__imp__sub_8308A700);
REX_HOOK_RAW(sub_8308A700) {
  constexpr uint32_t kNotConnected = 1167;
  static std::array<std::atomic<int64_t>, 4> ask_again{};
  const uint32_t user = ctx.r3.u32;
  const int64_t now = NowMs();
  if (user < 4 && now < ask_again[user].load(std::memory_order_relaxed)) {
    ctx.r3.u64 = kNotConnected;
    return;
  }
  __imp__sub_8308A700(ctx, base);
  if (user < 4) {
    ask_again[user].store(ctx.r3.u32 == kNotConnected ? now + 500 : 0, std::memory_order_relaxed);
  }
}

// 5. Direct3D Swap / Present (legomarvel_recomp.70.cpp: sub_83098D20 -> VdSwap).
// Promotes render thread QoS, keeps True Fullscreen aspect synced, and logs pacing.
REX_EXTERN(__imp__sub_83098D20);
REX_HOOK_RAW(sub_83098D20) {
  MarkFrameThread("render");
  SyncGuestAspectConstant(base);
  static Clock::time_point last = Clock::now();
  static std::array<uint32_t, 6> buckets{};
  static uint32_t frames = 0;
  const auto now = Clock::now();
  const double ms = std::chrono::duration<double, std::milli>(now - last).count();
  last = now;
  ++buckets[ms < 15 ? 0 : ms < 19 ? 1 : ms < 31 ? 2 : ms < 36 ? 3 : ms < 51 ? 4 : 5];
  if (++frames % 300 == 0) {
    REXLOG_INFO("Pacing: ms between frames: <15 {}, 15-19 {}, 19-31 {}, 31-36 {}, 36-51 {}, >51 {}",
                buckets[0], buckets[1], buckets[2], buckets[3], buckets[4], buckets[5]);
    buckets.fill(0);
  }
  __imp__sub_83098D20(ctx, base);
}

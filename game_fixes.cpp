// LEGO Marvel Super Heroes: game-specific host hooks for iOS thermal & frame-pacing optimization.
//
// Target binary: default.xex (Marvel.master.pe)
// Title ID: 57520835, Media ID: 2B718CEF, Version: 0.0.0.2
// SHA-256: 45b33d741d4aeada130f3896e629183e80c5e3a2def9dfdfe7a08825e51d851a

#include "legomarvel_pch.h"

#include <pthread.h>
#include <sched.h>
#include <time.h>

#include <array>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdlib>

#include <rex/logging/log_category.h>

namespace {
using Clock = std::chrono::steady_clock;

int64_t NowMs() {
  return Clock::now().time_since_epoch() / std::chrono::milliseconds(1);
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

// 1. XDK Direct3D GPU spin-wait loop (legomarvel_recomp.119.cpp: sub_83092890).
// On Xbox 360 this loops 4x8 `db16cyc` pauses while checking GPU fences/ring space and returns 1
// to keep waiting. Because `db16cyc` translates to a no-op on ARM64, the thread otherwise spins a
// performance core at 100% non-stop, causing heavy heat and thermal throttling on iPhone.
// Yield during the first 1 ms so short waits finish immediately, then sleep 0.1 ms per check.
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

// 2. XInputGetState wrapper (legomarvel_recomp.102.cpp: sub_8308A700 -> XamInputGetState).
// LEGO titles poll all 4 controller ports every frame. Each poll queries the iOS UI thread via
// SDL3. Cache ERROR_DEVICE_NOT_CONNECTED (1167) for 500 ms per disconnected slot to avoid
// unnecessary cross-thread stalls.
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

// 3. Direct3D Swap / Present (legomarvel_recomp.70.cpp: sub_83098D20 -> VdSwap).
// Promotes the render thread to QOS_CLASS_USER_INTERACTIVE so iOS does not demote it to
// efficiency cores when warm, and periodically logs frame pacing statistics.
REX_EXTERN(__imp__sub_83098D20);
REX_HOOK_RAW(sub_83098D20) {
  MarkFrameThread("render");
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

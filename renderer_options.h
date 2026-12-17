// Metal renderer options LEGO Marvel Super Heroes uses on every host.
#pragma once

#include <cstdlib>
#include <string>

namespace legomarvel {

// Synchronous shader compilation by default so every shader is complete before drawing.
inline constexpr bool kBackgroundByDefault = false;

// Default target frame rate: 120 FPS (unlocks 60/120 Hz ProMotion; user can switch to
// 30 / 60 / 120 / Max in Settings).
inline constexpr int kDefaultTargetFps = 120;

// Call before the app initializes so the Metal driver sees all options.
// targetFps:
//   30  -> native console 30 FPS pacing (guest_display_refresh_cap=true, framerate_limit=30)
//   60  -> unlocked vblank paced at 60 FPS
//   120 -> unlocked vblank paced at 120 FPS (requires ProMotion + CADisableMinimumFrameDurationOnPhone)
//   0   -> uncapped maximum FPS
inline void ConfigureShaders(bool background = kBackgroundByDefault,
                             int targetFps = kDefaultTargetFps) {
  std::string options = "--async_shader_compilation=";
  options += background ? "true" : "false";
  options += " --metal_prebuild_stored_pipelines=true";
  options += " --metal_allow_tearing=true";
  if (targetFps == 30) {
    options += " --guest_display_refresh_cap=true --framerate_limit=30";
  } else {
    options += " --guest_display_refresh_cap=false --framerate_limit=" + std::to_string(targetFps);
  }
  if (const char* given = std::getenv("REX_METAL_OPTIONS"); given && *given) {
    options += std::string(" ") + given;
  }
  setenv("REX_METAL_OPTIONS", options.c_str(), 1);
}

}  // namespace legomarvel

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <format>
#include <string>
#include <system_error>
#include <vector>

#include <rex/app/title_app.h>
#include <rex/apu/audio_system.h>
#include <rex/logging/log_category.h>
#include <rex/ui/ui_system.h>

#include "legomarvel_init.h"
#include "background_shaders.h"
#include "cpu_report.h"
#include "renderer_options.h"
#include "shader_store_seed.h"
#include "game_overlay.h"
#include "game_settings.h"

#include <SDL3/SDL_hints.h>
#include <SDL3/SDL_main.h>

// Lightweight CADisplayLink target that requests 120 Hz ProMotion on iPhones when targeting >60 FPS.
@interface ProMotionBooster : NSObject
@property(nonatomic, strong) CADisplayLink* link;
- (void)startForTargetFps:(int)targetFps;
- (void)stop;
@end

@implementation ProMotionBooster
- (void)onTick:(CADisplayLink*)sender {
  (void)sender;
}
- (void)startForTargetFps:(int)targetFps {
  [self stop];
  if (targetFps == 30 || targetFps == 60) {
    return;
  }
  CADisplayLink* dl = [CADisplayLink displayLinkWithTarget:self selector:@selector(onTick:)];
  if (@available(iOS 15.0, *)) {
    const float peak = (targetFps == 0 || targetFps >= 120) ? 120.0f : static_cast<float>(targetFps);
    dl.preferredFrameRateRange = CAFrameRateRangeMake(60.0f, peak, peak);
  }
  [dl addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
  self.link = dl;
}
- (void)stop {
  [self.link invalidate];
  self.link = nil;
}
@end

namespace {

namespace fs = std::filesystem;

// What installing the shipped shader store did, logged once logging is up.
std::vector<std::string> g_shader_store_seeding;

std::string Lowercase(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return s;
}

bool HasDefaultXex(const fs::path& dir) {
  std::error_code ec;
  if (!fs::is_directory(dir, ec)) {
    return false;
  }
  for (const auto& entry : fs::directory_iterator(dir, ec)) {
    if (entry.is_regular_file(ec) && Lowercase(entry.path().filename().string()) == "default.xex") {
      return true;
    }
  }
  return false;
}

std::string FindGameRoot(const std::string& documents) {
  std::error_code ec;
  const fs::path root(documents);
  const fs::path preferredIso = root / "LegoMarvel.iso";
  if (fs::is_regular_file(preferredIso, ec)) {
    return preferredIso.string();
  }
  for (const auto& entry : fs::directory_iterator(root, ec)) {
    if (entry.is_regular_file(ec) && Lowercase(entry.path().extension().string()) == ".iso") {
      return entry.path().string();
    }
  }
  const fs::path extractedFolder = root / "LegoMarvel";
  if (HasDefaultXex(extractedFolder)) {
    return extractedFolder.string();
  }
  if (HasDefaultXex(root)) {
    return root.string();
  }
  return preferredIso.string();
}

int SavedTargetFps() {
  NSString* stored = [NSUserDefaults.standardUserDefaults stringForKey:@"ReXGlue.gpu.frame_limit"];
  if (!stored || stored.length == 0) {
    return legomarvel::kDefaultTargetFps;
  }
  const int val = stored.intValue;
  if (val == 0 || val == 30 || val == 60 || val == 120) {
    return val;
  }
  return legomarvel::kDefaultTargetFps;
}

class LegoMarvelApp final : public rex::app::TitleApp {
 public:
  explicit LegoMarvelApp(int targetFps) : TitleApp("legomarvel", kPPCImageConfig) {
    legomarvel::ConfigureShaders(background_shaders::Enabled(legomarvel::kBackgroundByDefault),
                                 targetFps);
  }

 protected:
  rex::Result<void> OnTitleLaunch(rex::kernel::TitleRuntime& title) override {
    for (const std::string& line : g_shader_store_seeding) {
      REXLOG_INFO("Shader store: {}", line);
    }
    return TitleApp::OnTitleLaunch(title);
  }
};

void AppendGraphicsDriver(std::vector<std::string>& settings, int targetFps) {
  const bool asyncShaders = background_shaders::Enabled(legomarvel::kBackgroundByDefault);
  settings.emplace_back("--gpu.xenos.store_shaders=true");
  settings.emplace_back(asyncShaders ? "--gpu.xenos.async_shader_compilation=true"
                                     : "--gpu.xenos.async_shader_compilation=false");
  settings.emplace_back("--gpu.frame_limit=" + std::to_string(targetFps));
  settings.emplace_back("--gpu.xenos.gamma_render_target_as_unorm16=false");

  NSString* metal = [NSBundle.mainBundle.privateFrameworksPath
      stringByAppendingPathComponent:@"librexgpu-xenos-metal.dylib"];
  const char* choice = std::getenv("LEGOMARVEL_GPU");
  const bool vulkan = choice && std::string(choice) == "vulkan";
  if (!vulkan && [NSFileManager.defaultManager fileExistsAtPath:metal]) {
    settings.emplace_back("--gpu.driver=metal");
    return;
  }
  for (const char* setting : {
           "--gpu.driver=vulkan",
           "--gpu.vulkan.async_skip_incomplete_frames=false",
           "--gpu.vulkan.upload_guest_memory_at_submission_start=true",
           "--gpu.vulkan.submit_on_primary_buffer_end=false",
           "--gpu.xenos.readback_memexport=false",
           "--gpu.anisotropic_override=0",
       }) {
    settings.emplace_back(setting);
  }
}

}  // namespace

int main(int argc, char** argv) {
  @autoreleasepool {
    UIApplication.sharedApplication.idleTimerDisabled = YES;

    NSURL* documents = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory
                                                            inDomains:NSUserDomainMask].firstObject;
    const char* path = documents.fileSystemRepresentation;
    if (!path) {
      NSLog(@"LEGO Marvel could not find the app's Documents directory.");
      return 1;
    }

    const int targetFps = SavedTargetFps();
    ProMotionBooster* booster = [ProMotionBooster new];
    [booster startForTargetFps:targetFps];

    const std::string root(path);
    const std::string gameRoot = FindGameRoot(root);
    NSLog(@"LEGO Marvel game root: %s (target FPS: %d)", gameRoot.c_str(), targetFps);

    std::vector<std::string> settings{
        "--app.root=" + root,
        "--title.game_root=" + gameRoot,
        "--ui.sdl.high_pixel_density=false",
        "--apu.driver=remoteio",
        "--hid.shared_pads=true",
        "--kernel.headless=true",
    };
    AppendGraphicsDriver(settings, targetFps);
    AppendGraphicsPreferences(settings);
    for (int i = 1; i < argc; ++i) {
      settings.emplace_back(argv[i]);
    }
    {
      const auto start = std::chrono::steady_clock::now();
      g_shader_store_seeding = shader_store::SeedFromBundle();
      g_shader_store_seeding.push_back(std::format(
          "seeding took {} ms", std::chrono::duration_cast<std::chrono::milliseconds>(
                                    std::chrono::steady_clock::now() - start)
                                    .count()));
    }
    SDL_SetHint(SDL_HINT_ORIENTATIONS, "LandscapeLeft LandscapeRight");
    LegoMarvelApp game(targetFps);
    if (game.Init(rex::CLIArgList::Parse(settings))) {
      GameOverlay* overlay = nil;
      if (const auto window = game.GetUI().GetNativeWindow();
          window && window->type == rex::NativeWindow::Type::kUIKit) {
        UIWindow* uiWindow = (__bridge UIWindow*)window->window;
        overlay = [[GameOverlay alloc] initWithGraphics:game.GetGraphics()];
        overlay.frame = uiWindow.bounds;
        [uiWindow addSubview:overlay];
      }
      if (game.LaunchTitle()) {
        auto audioReport = std::chrono::steady_clock::now();
        uint64_t audioUnderruns = 0;
        CpuReport cpuReport;
        while (game.RunFrame()) {
          @autoreleasepool {
            [overlay refresh];
          }
          if (const std::string line = cpuReport.Update(); !line.empty()) {
            REXLOG_INFO("{}", line);
          }
          if (const auto now = std::chrono::steady_clock::now();
              now - audioReport >= std::chrono::seconds(5)) {
            const rex::apu::AudioStats stats = game.GetAudio().GetStats();
            if (stats.underruns != audioUnderruns) {
              REXLOG_INFO("Audio: {} empty stream periods in the last 5 s; {} streams, {} frames "
                          "queued, latency {} us",
                          stats.underruns - audioUnderruns, stats.open_streams,
                          stats.queued_frames, stats.latency_us);
              audioUnderruns = stats.underruns;
            }
            audioReport = now;
          }
        }
      }
      [overlay disconnect];
    }
    [booster stop];
    return game.Shutdown();
  }
}

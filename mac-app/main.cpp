// Windowed macOS host for LEGO Marvel Super Heroes, for testing without an iPhone.

#include <objc/message.h>
#include <objc/runtime.h>

#include <cstdint>
#include <cstdlib>

#include <rex/app/title_app.h>

#include "generated/default/legomarvel_init.h"
#include "renderer_options.h"

static void PreventAppNap() {
  const auto cls = [](const char* name) { return reinterpret_cast<id>(objc_getClass(name)); };
  const id info = reinterpret_cast<id (*)(id, SEL)>(objc_msgSend)(
      cls("NSProcessInfo"), sel_registerName("processInfo"));
  const id reason = reinterpret_cast<id (*)(id, SEL, const char*)>(objc_msgSend)(
      cls("NSString"), sel_registerName("stringWithUTF8String:"), "game running");
  const id activity = reinterpret_cast<id (*)(id, SEL, uint64_t, id)>(objc_msgSend)(
      info, sel_registerName("beginActivityWithOptions:reason:"), 0xFF00FFFFFFULL, reason);
  reinterpret_cast<id (*)(id, SEL)>(objc_msgSend)(activity, sel_registerName("retain"));
}

class LegoMarvelApp : public rex::app::TitleApp {
 public:
  LegoMarvelApp() : TitleApp("legomarvel", kPPCImageConfig) {
    const char* background = std::getenv("LEGOMARVEL_BACKGROUND_SHADERS");
    legomarvel::ConfigureShaders(background ? *background == '1' : legomarvel::kBackgroundByDefault);
  }

 protected:
  rex::Result<void> OnTitleLaunch(rex::kernel::TitleRuntime& title) override {
    PreventAppNap();
    return TitleApp::OnTitleLaunch(title);
  }
};

REX_TITLE_APP(LegoMarvelApp)

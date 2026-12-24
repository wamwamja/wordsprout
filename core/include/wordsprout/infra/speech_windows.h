#pragma once

#include <windows.h>
#include <sapi.h>
#include <wrl/client.h>

namespace ws {

// The caller must have initialized COM on this thread.
Microsoft::WRL::ComPtr<ISpVoice> windows_english_voice();

}  // namespace ws

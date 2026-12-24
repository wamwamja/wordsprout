#pragma once

#include <flutter/binary_messenger.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include "windows_audio.h"

class PlatformChannel {
 public:
  PlatformChannel(flutter::BinaryMessenger* messenger, HWND window);
  ~PlatformChannel();

  static constexpr UINT kTrayMessage = WM_APP + 1;
  bool HideForSharing();
  void HandleTrayEvent(LPARAM event);
  void RestoreTrayIcon();

 private:
  void HandleCall(const flutter::MethodCall<flutter::EncodableValue>& call,
                  flutter::MethodResult<flutter::EncodableValue>& result);
  void SetSharing(bool sharing);
  void ShowWindowFromTray();

  HWND window_;
  bool sharing_ = false;
  bool tray_icon_ = false;
  WindowsAudio audio_;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
};

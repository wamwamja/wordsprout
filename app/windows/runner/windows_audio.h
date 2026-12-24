#pragma once

#include <windows.h>
#include <mfplay.h>
#include <mmsystem.h>
#include <string>
#include <vector>

#include "wordsprout/infra/speech_windows.h"

class WindowsAudio {
 public:
  WindowsAudio();
  ~WindowsAudio();

  bool StartRecording();
  bool StopRecording(const std::wstring& path);
  void Play(const std::wstring& path);
  void Speak(const std::wstring& text);
  void Stop();

 private:
  bool media_started_;
  Microsoft::WRL::ComPtr<IMFPMediaPlayer> player_;
  Microsoft::WRL::ComPtr<ISpVoice> voice_;
  HWAVEIN recorder_ = nullptr;
  bool prepared_ = false;
  WAVEHDR recording_{};
  std::vector<char> samples_;
};

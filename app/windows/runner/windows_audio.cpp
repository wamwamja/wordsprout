#include "windows_audio.h"

#include <mfapi.h>

#include <algorithm>
#include <cstdint>
#include <filesystem>
#include <fstream>

namespace {

constexpr DWORD kSampleRate = 22050;
constexpr WORD kFrameBytes = 2;
constexpr DWORD kBytesPerSecond = kSampleRate * kFrameBytes;
constexpr DWORD kRecordingBytes = 10 * kBytesPerSecond;

void WriteNumber(std::ofstream& stream, std::uint32_t value, int bytes) {
  for (int index = 0; index < bytes; ++index) {
    stream.put(static_cast<char>(value & 0xff));
    value >>= 8;
  }
}

bool WriteWave(const std::wstring& path, const char* data, DWORD size) {
  std::ofstream stream(std::filesystem::path(path), std::ios::binary | std::ios::trunc);
  stream.write("RIFF", 4);
  WriteNumber(stream, 36 + size, 4);
  stream.write("WAVEfmt ", 8);
  WriteNumber(stream, 16, 4);
  WriteNumber(stream, WAVE_FORMAT_PCM, 2);
  WriteNumber(stream, 1, 2);
  WriteNumber(stream, kSampleRate, 4);
  WriteNumber(stream, kBytesPerSecond, 4);
  WriteNumber(stream, kFrameBytes, 2);
  WriteNumber(stream, 16, 2);
  stream.write("data", 4);
  WriteNumber(stream, size, 4);
  stream.write(data, size);
  stream.close();
  return static_cast<bool>(stream);
}

}  // namespace

WindowsAudio::WindowsAudio() : media_started_(SUCCEEDED(MFStartup(MF_VERSION))) {}

WindowsAudio::~WindowsAudio() {
  StopRecording({});
  Stop();
  voice_.Reset();
  if (media_started_) MFShutdown();
}

bool WindowsAudio::StartRecording() {
  if (recorder_) return false;
  Stop();
  WAVEFORMATEX format{WAVE_FORMAT_PCM, 1, kSampleRate, kBytesPerSecond,
                      kFrameBytes, 16, 0};
  samples_.resize(kRecordingBytes);
  if (waveInOpen(&recorder_, WAVE_MAPPER, &format, 0, 0, CALLBACK_NULL) !=
      MMSYSERR_NOERROR) {
    recorder_ = nullptr;
    return false;
  }
  recording_ = {};
  recording_.lpData = samples_.data();
  recording_.dwBufferLength = kRecordingBytes;
  prepared_ = waveInPrepareHeader(recorder_, &recording_, sizeof(recording_)) ==
              MMSYSERR_NOERROR;
  if (prepared_ &&
      waveInAddBuffer(recorder_, &recording_, sizeof(recording_)) == MMSYSERR_NOERROR &&
      waveInStart(recorder_) == MMSYSERR_NOERROR) {
    return true;
  }
  StopRecording({});
  return false;
}

bool WindowsAudio::StopRecording(const std::wstring& path) {
  if (!recorder_) return false;
  const auto reset = waveInReset(recorder_);
  if (prepared_) waveInUnprepareHeader(recorder_, &recording_, sizeof(recording_));
  waveInClose(recorder_);
  recorder_ = nullptr;
  prepared_ = false;
  const auto size = std::min(recording_.dwBytesRecorded, kRecordingBytes);
  return reset == MMSYSERR_NOERROR && size > 0 && !path.empty() &&
         WriteWave(path, samples_.data(), size - size % kFrameBytes);
}

void WindowsAudio::Play(const std::wstring& path) {
  Stop();
  if (media_started_ && !path.empty()) {
    MFPCreateMediaPlayer(path.c_str(), TRUE, MFP_OPTION_NONE, nullptr, nullptr, &player_);
  }
}

void WindowsAudio::Speak(const std::wstring& text) {
  Stop();
  if (text.empty()) return;
  if (!voice_) voice_ = ws::windows_english_voice();
  if (voice_) voice_->Speak(text.c_str(), SPF_ASYNC | SPF_IS_NOT_XML, nullptr);
}

void WindowsAudio::Stop() {
  if (player_) {
    player_->Shutdown();
    player_.Reset();
  }
  if (voice_) voice_->Speak(nullptr, SPF_ASYNC | SPF_PURGEBEFORESPEAK, nullptr);
}

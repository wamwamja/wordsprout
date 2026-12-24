#include "wordsprout/infra/lan_socket.h"

#include "platform_channel.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <wincodec.h>
#include <wincred.h>

#include <cstdint>
#include <cwchar>
#include <filesystem>
#include <optional>
#include <string>
#include <vector>

#include "resource.h"
#include "utils.h"

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;
namespace fs = std::filesystem;

std::string Argument(const EncodableValue* arguments, const char* key) {
  const auto* map = std::get_if<EncodableMap>(arguments);
  if (!map) return {};
  const auto value = map->find(EncodableValue(key));
  if (value == map->end()) return {};
  const auto* text = std::get_if<std::string>(&value->second);
  return text ? *text : std::string();
}

std::wstring Wide(const std::string& value) {
  return fs::u8path(value).wstring();
}

std::string ChooseFile(HWND window, const COMDLG_FILTERSPEC& filter,
                       const std::wstring& filename = {}) {
  ComPtr<IFileDialog> dialog;
  const auto& dialog_type = filename.empty() ? CLSID_FileOpenDialog : CLSID_FileSaveDialog;
  if (FAILED(CoCreateInstance(dialog_type, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&dialog)))) return {};
  DWORD options = 0;
  dialog->GetOptions(&options);
  dialog->SetOptions(options | FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR);
  dialog->SetFileTypes(1, &filter);
  if (!filename.empty()) {
    dialog->SetFileName(filename.c_str());
    dialog->SetDefaultExtension(L"zip");
  }
  ComPtr<IShellItem> item;
  wchar_t* path = nullptr;
  if (FAILED(dialog->Show(window)) || FAILED(dialog->GetResult(&item)) ||
      FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) return {};
  const auto result = Utf8FromUtf16(path);
  CoTaskMemFree(path);
  return result;
}

std::wstring TemporaryPath(const wchar_t* suffix) {
  wchar_t directory[MAX_PATH]{};
  const DWORD length = GetTempPathW(ARRAYSIZE(directory), directory);
  GUID id{};
  wchar_t name[40]{};
  if (length == 0 || length >= ARRAYSIZE(directory) ||
      FAILED(CoCreateGuid(&id)) || StringFromGUID2(id, name, ARRAYSIZE(name)) == 0) return {};
  return std::wstring(directory) + L"WordSprout-" + name + suffix;
}

bool CopyClipboardPng(HWND window, const std::wstring& filename) {
  if (!OpenClipboard(window)) return false;
  const auto bitmap = static_cast<HBITMAP>(GetClipboardData(CF_BITMAP));
  ComPtr<IWICImagingFactory> factory;
  ComPtr<IWICBitmap> source;
  const bool loaded = bitmap &&
      SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                                 IID_PPV_ARGS(&factory))) &&
      SUCCEEDED(factory->CreateBitmapFromHBITMAP(bitmap, nullptr, WICBitmapIgnoreAlpha,
                                                  &source));
  CloseClipboard();
  if (!loaded) return false;

  ComPtr<IWICStream> stream;
  ComPtr<IWICBitmapEncoder> encoder;
  ComPtr<IWICBitmapFrameEncode> frame;
  return SUCCEEDED(factory->CreateStream(&stream)) &&
      SUCCEEDED(stream->InitializeFromFilename(filename.c_str(), GENERIC_WRITE)) &&
      SUCCEEDED(factory->CreateEncoder(GUID_ContainerFormatPng, nullptr, &encoder)) &&
      SUCCEEDED(encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache)) &&
      SUCCEEDED(encoder->CreateNewFrame(&frame, nullptr)) &&
      SUCCEEDED(frame->Initialize(nullptr)) &&
      SUCCEEDED(frame->WriteSource(source.Get(), nullptr)) &&
      SUCCEEDED(frame->Commit()) && SUCCEEDED(encoder->Commit());
}

using Result = flutter::MethodResult<EncodableValue>;

void Credential(const std::string& method, const EncodableValue* arguments, Result& result) {
  const auto account = Argument(arguments, "account");
  if (account.empty()) {
    result.Error("credential_account", "缺少密钥账户");
    return;
  }
  const std::wstring target = L"WordSprout/" + Wide(account);
  if (method == "keychainRead") {
    PCREDENTIALW credential = nullptr;
    if (CredReadW(target.c_str(), CRED_TYPE_GENERIC, 0, &credential)) {
      std::string value;
      if (credential->CredentialBlobSize > 0) {
        value.assign(reinterpret_cast<const char*>(credential->CredentialBlob),
                     credential->CredentialBlobSize);
      }
      CredFree(credential);
      result.Success(EncodableValue(value));
      return;
    }
    if (GetLastError() == ERROR_NOT_FOUND) {
      result.Success();
      return;
    }
  } else if (method == "keychainDelete") {
    if (CredDeleteW(target.c_str(), CRED_TYPE_GENERIC, 0) ||
        GetLastError() == ERROR_NOT_FOUND) {
      result.Success(EncodableValue(true));
      return;
    }
  } else {
    auto value = Argument(arguments, "value");
    if (value.size() <= CRED_MAX_CREDENTIAL_BLOB_SIZE) {
      CREDENTIALW credential{};
      credential.Type = CRED_TYPE_GENERIC;
      credential.TargetName = const_cast<LPWSTR>(target.c_str());
      credential.CredentialBlobSize = static_cast<DWORD>(value.size());
      credential.CredentialBlob = reinterpret_cast<LPBYTE>(value.data());
      credential.Persist = CRED_PERSIST_LOCAL_MACHINE;
      if (CredWriteW(&credential, 0)) {
        result.Success(EncodableValue(true));
        return;
      }
    }
  }
  result.Error("credential_store", "Windows 凭据管理器操作失败");
}

NOTIFYICONDATAW TrayIcon(HWND window) {
  NOTIFYICONDATAW icon{};
  icon.cbSize = sizeof(icon);
  icon.hWnd = window;
  icon.uID = 1;
  icon.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  icon.uCallbackMessage = PlatformChannel::kTrayMessage;
  icon.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(icon.szTip, L"词芽 · 电视共享已开启");
  return icon;
}

}  // namespace

PlatformChannel::PlatformChannel(flutter::BinaryMessenger* messenger, HWND window)
    : window_(window),
      channel_(messenger, "wordsprout/platform", &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler(
      [this](const auto& call, std::unique_ptr<Result> result) {
        HandleCall(call, *result);
      });
}

PlatformChannel::~PlatformChannel() {
  channel_.SetMethodCallHandler(nullptr);
  if (tray_icon_) {
    auto icon = TrayIcon(window_);
    Shell_NotifyIconW(NIM_DELETE, &icon);
  }
}

void PlatformChannel::SetSharing(bool sharing) {
  sharing_ = sharing;
  if (sharing && !tray_icon_) {
    RestoreTrayIcon();
  } else if (!sharing && tray_icon_) {
    auto icon = TrayIcon(window_);
    Shell_NotifyIconW(NIM_DELETE, &icon);
    tray_icon_ = false;
    if (!IsWindowVisible(window_)) ShowWindowFromTray();
  }
}

void PlatformChannel::RestoreTrayIcon() {
  if (!sharing_) return;
  auto icon = TrayIcon(window_);
  tray_icon_ = Shell_NotifyIconW(NIM_ADD, &icon) != FALSE;
  if (!tray_icon_ && !IsWindowVisible(window_)) ShowWindowFromTray();
}

bool PlatformChannel::HideForSharing() {
  if (!tray_icon_) return false;
  ShowWindow(window_, SW_HIDE);
  return true;
}

void PlatformChannel::ShowWindowFromTray() {
  ShowWindow(window_, SW_RESTORE);
  SetForegroundWindow(window_);
}

void PlatformChannel::HandleTrayEvent(LPARAM event) {
  if (event == WM_LBUTTONUP) {
    ShowWindowFromTray();
  } else if (event == WM_RBUTTONUP) {
    POINT cursor{};
    if (!GetCursorPos(&cursor)) return;
    const HMENU menu = CreatePopupMenu();
    if (!menu) return;
    AppendMenuW(menu, MF_STRING, 1, L"打开词芽");
    AppendMenuW(menu, MF_STRING, 2, L"退出词芽");
    SetForegroundWindow(window_);
    const auto command = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
                                        cursor.x, cursor.y, 0, window_, nullptr);
    DestroyMenu(menu);
    if (command == 1) ShowWindowFromTray();
    if (command == 2) {
      SetSharing(false);
      PostMessageW(window_, WM_CLOSE, 0, 0);
    }
    PostMessageW(window_, WM_NULL, 0, 0);
  }
}

void PlatformChannel::HandleCall(const flutter::MethodCall<EncodableValue>& call,
                                 Result& result) {
  const auto& method = call.method_name();
  const auto* args = call.arguments();
  std::optional<std::string> path;
  if (method == "pickImage") {
    path = ChooseFile(window_, {L"图片", L"*.png;*.jpg;*.jpeg;*.webp;*.gif"});
  } else if (method == "pickAudio") {
    path = ChooseFile(window_, {L"音频", L"*.m4a;*.wav"});
  } else if (method == "pickBackupFile") {
    path = ChooseFile(window_, {L"词芽备份", L"*.zip"});
  } else if (method == "pickSnapshotFile") {
    path = ChooseFile(window_, {L"词芽快照", L"*.db;*.sqlite"});
  } else if (method == "pickSyncInvitation") {
    path = ChooseFile(window_, {L"配对邀请", L"*.json;*.wspair"});
  } else if (method == "chooseExportPath") {
    auto name = Argument(args, "suggestedName");
    path = ChooseFile(window_, {L"词芽备份", L"*.zip"},
                      name.empty() ? L"WordSprout.zip" : Wide(name));
  } else if (method == "readClipboardImage" || method == "stopRecording") {
    const bool clipboard = method == "readClipboardImage";
    const auto temporary = TemporaryPath(clipboard ? L".png" : L".wav");
    const bool saved = clipboard ? !temporary.empty() && CopyClipboardPng(window_, temporary)
                                 : audio_.StopRecording(temporary);
    if (saved) {
      path = Utf8FromUtf16(temporary.c_str());
    } else if (!temporary.empty()) {
      DeleteFileW(temporary.c_str());
    }
  } else if (method == "deviceName") {
    wchar_t name[MAX_COMPUTERNAME_LENGTH + 1]{};
    DWORD size = ARRAYSIZE(name);
    if (GetComputerNameW(name, &size)) path = Utf8FromUtf16(name);
  } else if (method == "lanAdapters") {
    EncodableList entries;
    for (const auto& adapter : ws::lan::adapters()) {
      entries.emplace_back(EncodableMap{
        {EncodableValue("address"), EncodableValue(ws::lan::ipv4_text(adapter.address))},
        {EncodableValue("netmask"), EncodableValue(ws::lan::ipv4_text(adapter.netmask))},
      });
    }
    result.Success(EncodableValue(entries));
    return;
  } else if (method == "startRecording") {
    result.Success(EncodableValue(audio_.StartRecording()));
    return;
  } else if (method == "playAudio") {
    audio_.Play(Wide(Argument(args, "path")));
  } else if (method == "speak") {
    audio_.Speak(Wide(Argument(args, "text")));
  } else if (method == "stopAudio") {
    audio_.Stop();
  } else if (method == "openPath") {
    const auto directory = Wide(Argument(args, "path"));
    if (!directory.empty()) ShellExecuteW(window_, L"open", directory.c_str(), nullptr, nullptr, SW_SHOW);
  } else if (method == "startTvHost" || method == "stopTvHost") {
    SetSharing(method == "startTvHost");
  } else if (method == "tvHostMode") {
    result.Success(EncodableValue("background"));
    return;
  } else if (method == "keychainRead" || method == "keychainSave" ||
             method == "keychainDelete") {
    Credential(method, args, result);
    return;
  } else {
    result.NotImplemented();
    return;
  }
  if (path && !path->empty()) result.Success(EncodableValue(*path));
  else result.Success();
}

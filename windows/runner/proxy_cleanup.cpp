#include "proxy_cleanup.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <ras.h>
#include <raserror.h>
#include <wininet.h>

#include <cstdint>
#include <string>
#include <variant>
#include <vector>

namespace {

constexpr wchar_t kInternetSettingsKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings";

std::string SetExternalProxy(int port) {
  std::vector<RASENTRYNAMEW> entries(1);
  entries.front().dwSize = sizeof(RASENTRYNAMEW);
  DWORD bytes = sizeof(RASENTRYNAMEW);
  DWORD count = 0;
  DWORD status =
      ::RasEnumEntriesW(nullptr, nullptr, entries.data(), &bytes, &count);
  if (status == ERROR_BUFFER_TOO_SMALL) {
    entries.resize((bytes + sizeof(RASENTRYNAMEW) - 1) / sizeof(RASENTRYNAMEW));
    entries.front().dwSize = sizeof(RASENTRYNAMEW);
    status = ::RasEnumEntriesW(nullptr, nullptr, entries.data(), &bytes, &count);
  }
  if (status != ERROR_SUCCESS) {
    return "Could not enumerate RAS connections: " + std::to_string(status);
  }

  std::wstring address = L"http://127.0.0.1:" + std::to_wstring(port);
  INTERNET_PER_CONN_OPTIONW options[2]{};
  options[0].dwOption = INTERNET_PER_CONN_FLAGS;
  options[0].Value.dwValue = PROXY_TYPE_DIRECT | PROXY_TYPE_PROXY;
  options[1].dwOption = INTERNET_PER_CONN_PROXY_SERVER;
  options[1].Value.pszValue = address.data();

  INTERNET_PER_CONN_OPTION_LISTW settings{};
  settings.dwSize = sizeof(settings);
  settings.dwOptionCount = 2;
  settings.pOptions = options;
  if (!::InternetSetOptionW(nullptr, INTERNET_OPTION_PER_CONNECTION_OPTION,
                            &settings, sizeof(settings))) {
    return "Could not set the LAN proxy: " + std::to_string(::GetLastError());
  }

  for (DWORD i = 0; i < count; ++i) {
    settings.pszConnection = entries[i].szEntryName;
    if (!::InternetSetOptionW(nullptr, INTERNET_OPTION_PER_CONNECTION_OPTION,
                              &settings, sizeof(settings))) {
      return "Could not set a RAS connection proxy: " +
             std::to_string(::GetLastError());
    }
  }
  if (!::InternetSetOptionW(nullptr, INTERNET_OPTION_SETTINGS_CHANGED, nullptr,
                            0)) {
    return "Could not notify WinINet of proxy settings: " +
           std::to_string(::GetLastError());
  }
  if (!::InternetSetOptionW(nullptr, INTERNET_OPTION_REFRESH, nullptr, 0)) {
    return "Could not refresh WinINet proxy settings: " +
           std::to_string(::GetLastError());
  }
  return {};
}

}  // namespace

void RegisterProxyHandoff(flutter::BinaryMessenger* messenger) {
  flutter::MethodChannel<flutter::EncodableValue> channel(
      messenger, "com.proxypin/windows_proxy",
      &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() != "handoff") {
      result->NotImplemented();
      return;
    }
    const auto* port = std::get_if<int32_t>(call.arguments());
    if (!port || *port <= 0 || *port > 65535) {
      result->Error("invalid_proxy_port");
      return;
    }
    const auto error = SetExternalProxy(*port);
    if (!error.empty()) {
      result->Error("proxy_handoff_failed", error);
      return;
    }
    result->Success();
  });
}

void ClearSystemProxy() {
  HKEY internet_settings = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, kInternetSettingsKey, 0,
                      KEY_SET_VALUE, &internet_settings) != ERROR_SUCCESS) {
    return;
  }

  DWORD disabled = 0;
  ::RegSetValueExW(internet_settings, L"ProxyEnable", 0, REG_DWORD,
                   reinterpret_cast<const BYTE*>(&disabled), sizeof(disabled));
  ::RegDeleteValueW(internet_settings, L"ProxyServer");
  ::RegDeleteValueW(internet_settings, L"ProxyOverride");
  ::RegCloseKey(internet_settings);

  ::InternetSetOptionW(nullptr, INTERNET_OPTION_SETTINGS_CHANGED, nullptr, 0);
  ::InternetSetOptionW(nullptr, INTERNET_OPTION_REFRESH, nullptr, 0);
}


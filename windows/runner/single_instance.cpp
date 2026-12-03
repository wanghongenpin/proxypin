#include "single_instance.h"

#include <string>

namespace {

// Shared base name for the mutex and the pipe. The session id is required
// because Local mutexes are already session-scoped, whereas pipe names live
// in a machine-wide namespace: without it a second logged-in user would
// fail to create its pipe and send the signal to the first user's instance.
std::wstring BaseName() {
  DWORD session_id = 0;
  ProcessIdToSessionId(GetCurrentProcessId(), &session_id);
  std::wstring name = L"ProxyPin_SingleInstance_v1_session" + std::to_wstring(session_id);
#ifdef _DEBUG
  // Debug builds (flutter run) do not enforce single instance so development
  // runs do not collide with an installed release instance.
  name += L"_debug";
#endif
  return name;
}

std::wstring MutexName() {
  return L"Local\\" + BaseName();
}

std::wstring PipeName() {
  return L"\\\\.\\pipe\\" + BaseName();
}

// Drain anything the client may write. The current protocol is a zero-byte
// connection, so this only guarantees a future writer cannot block before
// DisconnectNamedPipe is called.
void DrainPipe(HANDLE pipe) {
  char buffer[256];
  for (;;) {
    DWORD read = 0;
    if (ReadFile(pipe, buffer, sizeof(buffer), &read, nullptr)) {
      if (read == 0) {
        return;
      }
    } else {
      // ERROR_BROKEN_PIPE and friends: the client closed immediately,
      // which is the normal path.
      return;
    }
  }
}

// Second-process side: contact the running instance's pipe. On failure the
// process still exits: a duplicate window is never acceptable, while the
// worst case of giving up is a missed auto-foreground.
void SignalRunningInstance() {
  // The freshly launched process normally owns foreground rights; grant any
  // process (the first instance) permission to take over the foreground.
  AllowSetForegroundWindow(ASFW_ANY);

  const std::wstring pipe_name = PipeName();
  const DWORD kTotalBudgetMs = 5000;
  const DWORD kStepMs = 150;
  DWORD waited = 0;
  while (waited < kTotalBudgetMs) {
    // When the pipe does not exist yet WaitNamedPipeW fails immediately;
    // polling covers the startup race where the first instance has taken
    // the mutex but its watcher thread is not listening yet.
    if (!WaitNamedPipeW(pipe_name.c_str(), NMPWAIT_USE_DEFAULT_WAIT)) {
      Sleep(kStepMs);
      waited += kStepMs;
      continue;
    }
    HANDLE pipe = CreateFileW(pipe_name.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr,
                              OPEN_EXISTING, 0, nullptr);
    if (pipe != INVALID_HANDLE_VALUE) {
      CloseHandle(pipe);
      return;
    }
    // WaitNamedPipeW can succeed while CreateFileW still fails with
    // ERROR_PIPE_BUSY; that is the only error worth retrying. Anything
    // else (access denied, name not found, ...) has no retry path.
    if (GetLastError() != ERROR_PIPE_BUSY) {
      break;
    }
    Sleep(kStepMs);
    waited += kStepMs;
  }
  OutputDebugStringW(L"ProxyPin single instance: running instance unreachable, exiting anyway\n");
}

DWORD WINAPI WatcherThread(LPVOID param) {
  HWND main_window = reinterpret_cast<HWND>(param);
  const std::wstring pipe_name = PipeName();
  // PIPE_REJECT_REMOTE_CLIENTS hardens the pipe against SMB remote clients,
  // but some hardened NPFS configurations reject it with
  // ERROR_INVALID_PARAMETER: downgrade once instead of failing forever.
  DWORD open_mode = PIPE_ACCESS_DUPLEX | PIPE_REJECT_REMOTE_CLIENTS;

  for (;;) {
    HANDLE pipe = CreateNamedPipeW(pipe_name.c_str(), open_mode,
                                   PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT,
                                   PIPE_UNLIMITED_INSTANCES, 4096, 4096, 0, nullptr);
    if (pipe == INVALID_HANDLE_VALUE) {
      if (open_mode != PIPE_ACCESS_DUPLEX &&
          GetLastError() == ERROR_INVALID_PARAMETER) {
        OutputDebugStringW(L"ProxyPin single instance: PIPE_REJECT_REMOTE_CLIENTS "
                           L"unsupported, using plain duplex mode\n");
        open_mode = PIPE_ACCESS_DUPLEX;
        continue;
      }
      Sleep(1000);
      continue;
    }

    BOOL connected = ConnectNamedPipe(pipe, nullptr);
    if (!connected && GetLastError() == ERROR_PIPE_CONNECTED) {
      connected = TRUE;
    }
    if (connected) {
      DrainPipe(pipe);
      // Posting to a destroyed HWND fails safely; in this app the main
      // window lives until process exit.
      PostMessageW(main_window, single_instance::BringToFrontMessage(), 0, 0);
      DisconnectNamedPipe(pipe);
    }
    CloseHandle(pipe);
  }
}

}  // namespace

namespace single_instance {

bool Acquire() {
  HANDLE mutex = CreateMutexW(nullptr, FALSE, MutexName().c_str());
  if (mutex == nullptr) {
    // e.g. ERROR_ACCESS_DENIED in a mixed elevated/non-elevated launch:
    // treat as "already running" to avoid duplicate windows.
    SignalRunningInstance();
    return false;
  }
  if (GetLastError() == ERROR_ALREADY_EXISTS) {
    CloseHandle(mutex);
    SignalRunningInstance();
    return false;
  }
  // First instance: intentionally keep the handle open for the whole
  // process lifetime. The named object stays alive via the handle and the
  // OS reclaims it on exit/crash, so the next launch can acquire it.
  return true;
}

void StartWatcher(HWND main_window) {
  HANDLE thread = CreateThread(nullptr, 0, &WatcherThread, main_window, 0, nullptr);
  if (thread != nullptr) {
    // Detach: the thread handle is not needed and the thread dies with the
    // process.
    CloseHandle(thread);
  }
}

UINT BringToFrontMessage() {
  static const UINT message_id = RegisterWindowMessageW(L"ProxyPin::BringToFront");
  return message_id;
}

void BringWindowToForeground(HWND window) {
  if (!IsWindow(window)) {
    return;
  }

  // Restore visibility first. SW_RESTORE both un-hides and un-minimizes;
  // plain SW_SHOW does not restore a minimized window, so the order matters.
  if (IsIconic(window)) {
    ShowWindow(window, SW_RESTORE);
  } else if (!IsWindowVisible(window)) {
    ShowWindow(window, SW_SHOW);
  }

  BringWindowToTop(window);

  // Attach to the current foreground thread to bypass the SetForegroundWindow
  // foreground lock.
  const DWORD current_thread = GetCurrentThreadId();
  DWORD foreground_thread = 0;
  if (HWND foreground = GetForegroundWindow()) {
    foreground_thread = GetWindowThreadProcessId(foreground, nullptr);
  }
  bool attached = false;
  if (foreground_thread != 0 && foreground_thread != current_thread) {
    attached = AttachThreadInput(current_thread, foreground_thread, TRUE) != 0;
  }

  SetWindowPos(window, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE);
  const BOOL foreground_ok = SetForegroundWindow(window);
  SetActiveWindow(window);
  SetFocus(window);

  if (attached) {
    AttachThreadInput(current_thread, foreground_thread, FALSE);
  }

  if (!foreground_ok) {
    FLASHWINFO flash{};
    flash.cbSize = sizeof(flash);
    flash.hwnd = window;
    flash.dwFlags = FLASHW_ALL | FLASHW_TIMERNOFG;
    flash.uCount = 3;
    FlashWindowEx(&flash);
  }
}

}  // namespace single_instance

#pragma once

#include <windows.h>

// Single-instance support for Windows (issue #1016).
//
// When a second process is launched it must not create another window.
// Instead it signals the already running instance through a named pipe,
// the first instance restores and foregrounds its main window, and the
// second process exits immediately. desktop_multi_window child windows
// are in-process Flutter engines that never re-enter wWinMain, so the
// process-wide mutex does not affect them.
namespace single_instance {

// Call as early as possible in wWinMain.
// Returns true when this is the first instance: the caller proceeds with
// normal startup. The mutex handle is kept for the whole process lifetime
// and is reclaimed by the OS on exit or crash.
// Returns false when another instance is already running (or the mutex
// could not be acquired, e.g. due to permissions): the running instance
// has been signaled to foreground its window and the caller must return
// immediately instead of creating a window.
bool Acquire();

// Call on the first instance after the main window is created.
// Spawns a detached background thread that listens on the named pipe and
// posts BringToFrontMessage() to |main_window| for every connection.
// The thread must not be joined; it terminates with the process.
void StartWatcher(HWND main_window);

// Registered window message id; both processes resolve the same string to
// the same value.
UINT BringToFrontMessage();

// Invoke from the main window's MessageHandler (UI thread): restores the
// window from tray-hidden / minimized / normal state and attempts to
// foreground it, falling back to a taskbar flash when activation is denied.
void BringWindowToForeground(HWND window);

}  // namespace single_instance

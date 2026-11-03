"""Can the test client run on a Windows desktop of its own, so a real mouse position and keys can be given to it without touching the
user's cursor and keyboard? (Windows has several desktops per login session; input sent by a thread attached to one of them
goes to that desktop only.)

Steps: create the desktop, start the client on it, attach this thread to it, move the cursor there and watch whether the cursor of the
user's desktop moved, and whether the game answers to the mouse (the GUI debug rectangles follow hover).

Usage: python tools/ui/desktop_probe.py
"""
import ctypes
import ctypes.wintypes as wt
import os
import pathlib
import sys
import time

os.environ.setdefault("LB_INSTANCE", "t")  # its own game, never the sample game
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent))

import integration_test as t  # noqa: E402
import player_test as pt  # noqa: E402

user32 = ctypes.windll.user32
kernel32 = ctypes.windll.kernel32
DESKTOP_ALL = 0x01FF | 0x000F0000  # all access
NAME = "lbdesk"


class STARTUPINFO(ctypes.Structure):
    _fields_ = [("cb", wt.DWORD), ("lpReserved", wt.LPWSTR), ("lpDesktop", wt.LPWSTR), ("lpTitle", wt.LPWSTR), ("dwX", wt.DWORD),
                ("dwY", wt.DWORD), ("dwXSize", wt.DWORD), ("dwYSize", wt.DWORD), ("dwXCountChars", wt.DWORD),
                ("dwYCountChars", wt.DWORD), ("dwFillAttribute", wt.DWORD), ("dwFlags", wt.DWORD), ("wShowWindow", wt.WORD),
                ("cbReserved2", wt.WORD), ("lpReserved2", ctypes.c_void_p), ("hStdInput", wt.HANDLE), ("hStdOutput", wt.HANDLE),
                ("hStdError", wt.HANDLE)]


class PROCESS_INFORMATION(ctypes.Structure):
    _fields_ = [("hProcess", wt.HANDLE), ("hThread", wt.HANDLE), ("dwProcessId", wt.DWORD), ("dwThreadId", wt.DWORD)]


def start_client_on(desktop):
    t.instance_config("config-client", "client-data")
    pt.stop_old_clients()
    command = (f'"{t.FACTORIO}" --config "{pt.CLIENT_CONFIG}" --mp-connect 127.0.0.1:{t.GAME_PORT} --mod-directory "{t.MODS}"')
    os.environ["SteamAppId"] = os.environ["SteamGameId"] = "427520"
    info = STARTUPINFO()
    info.cb = ctypes.sizeof(info)
    info.lpDesktop = f"WinSta0\\{desktop}"
    process = PROCESS_INFORMATION()
    ok = kernel32.CreateProcessW(None, ctypes.create_unicode_buffer(command), None, None, False, 0, None, None, ctypes.byref(info),
                                 ctypes.byref(process))
    if not ok:
        raise RuntimeError(f"CreateProcess failed: {ctypes.GetLastError()}")
    pt.CLIENT_PID.write_text(str(process.dwProcessId))
    return process.dwProcessId


def windows_on(hdesk):
    found = []

    @ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
    def each(hwnd, _):
        length = user32.GetWindowTextLengthW(hwnd)
        buffer = ctypes.create_unicode_buffer(length + 1)
        user32.GetWindowTextW(hwnd, buffer, length + 1)
        found.append((hwnd, buffer.value))
        return True

    user32.EnumDesktopWindows(hdesk, each, 0)
    return found


def cursor():
    point = wt.POINT()
    user32.GetCursorPos(ctypes.byref(point))
    return point.x, point.y


def main() -> int:
    hdesk = user32.CreateDesktopW(NAME, None, None, 0, DESKTOP_ALL, None)
    if not hdesk:
        print("CreateDesktop failed", ctypes.GetLastError())
        return 1
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pid = start_client_on(NAME)
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        print("windows on the new desktop:", [w for w in windows_on(hdesk) if w[1]][:5])
        game.run("local p = game.players[1] p.cursor_stack.set_stack{name='blueprint'} p.cursor_stack.set_blueprint_entities{"
                 "{entity_number=1, name='assembling-machine-2', position={x=1.5, y=1.5}, recipe='iron-gear-wheel'}} p.opened = p.cursor_stack")
        game.wait_ticks(30)
        import threading
        result = {}
        WM_KEYDOWN, WM_KEYUP, WM_MOUSEMOVE, WM_LBUTTONDOWN, WM_LBUTTONUP = 0x100, 0x101, 0x200, 0x201, 0x202

        def post(hwnd, message, wparam, lparam):
            user32.PostMessageW(hwnd, message, wparam, lparam)

        def chord(hwnd, vk):
            for down, code in ((True, 0x11), (True, vk), (False, vk), (False, 0x11)):
                scan = user32.MapVirtualKeyW(code, 0)
                post(hwnd, WM_KEYDOWN if down else WM_KEYUP, code, 1 | (scan << 16) | (0 if down else (3 << 30)))
                time.sleep(0.1)

        def at(x, y):
            return (y << 16) | (x & 0xFFFF)

        def on_other_desktop():
            result["attached"] = bool(user32.SetThreadDesktop(hdesk))
            hwnd = [w for w in windows_on(hdesk) if w[1].startswith("Factorio")][0][0]
            user32.SetForegroundWindow(hwnd)
            user32.SetFocus(hwnd)
            time.sleep(0.5)
            chord(hwnd, 0x74)  # Ctrl+F5
            for step in range(6):
                post(hwnd, WM_MOUSEMOVE, 0, at(1047 + step * 2, 580 + step))
                time.sleep(0.2)
            result["done"] = True

        worker = threading.Thread(target=on_other_desktop)
        worker.start()
        worker.join()
        game.wait_ticks(40)
        game.run('game.take_screenshot{player=1, path="ui/desk-hover.png", show_gui=true, force_render=true}')
        game.wait_ticks(20)
        print(result)
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
        user32.CloseDesktop(hdesk)
    return 0


if __name__ == "__main__":
    sys.exit(main())

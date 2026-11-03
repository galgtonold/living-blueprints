"""Can the game's own GUI inspectors (Ctrl+F5 "GUI debug", Ctrl+F6 "GUI style view") be switched on without touching the user's keyboard?

Keys are posted to the test client's window only (PostMessage), so the keyboard and mouse of the desktop are not used.
Usage: python tools/ui/probe_debug.py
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
WM_KEYDOWN, WM_KEYUP, WM_SYSKEYDOWN, WM_SYSKEYUP = 0x0100, 0x0101, 0x0104, 0x0105
VK_CONTROL, VK_F5, VK_F6, VK_F7 = 0x11, 0x74, 0x75, 0x76


def window_of(pid):
    found = []

    @ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)
    def each(hwnd, _):
        owner = wt.DWORD()
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(owner))
        if owner.value == pid and user32.IsWindowVisible(hwnd):
            length = user32.GetWindowTextLengthW(hwnd)
            buffer = ctypes.create_unicode_buffer(length + 1)
            user32.GetWindowTextW(hwnd, buffer, length + 1)
            found.append((hwnd, buffer.value))
        return True

    user32.EnumWindows(each, 0)
    return found


def key(hwnd, vk, down):
    scan = user32.MapVirtualKeyW(vk, 0)
    lparam = 1 | (scan << 16) | (0 if down else (1 << 30) | (1 << 31))
    user32.PostMessageW(hwnd, WM_KEYDOWN if down else WM_KEYUP, vk, lparam)


WM_MOUSEMOVE = 0x0200


def hover(hwnd, x, y):
    user32.PostMessageW(hwnd, WM_MOUSEMOVE, 0, (y << 16) | (x & 0xFFFF))
    time.sleep(0.5)


def chord(hwnd, vk):
    key(hwnd, VK_CONTROL, True)
    time.sleep(0.1)
    key(hwnd, vk, True)
    time.sleep(0.1)
    key(hwnd, vk, False)
    key(hwnd, VK_CONTROL, False)
    time.sleep(0.5)


def shot(game, name):
    game.wait_ticks(20)
    game.run('game.take_screenshot{player=1, path="ui/dbg-%s.png", show_gui=true, force_render=true}' % name)
    game.wait_ticks(10)


def main() -> int:
    rcon = t.start_server()
    game = t.Game(rcon)
    try:
        pt.start_client()
        pt.wait_for_player(game)
        time.sleep(3)
        game.call("ensure_character")
        pid = int(pt.CLIENT_PID.read_text())
        windows = window_of(pid)
        print("windows of the client:", windows)
        hwnd = windows[0][0]
        game.run("local p = game.players[1] p.cursor_stack.set_stack{name='blueprint'} p.cursor_stack.set_blueprint_entities{"
                 "{entity_number=1, name='assembling-machine-2', position={x=1.5, y=1.5}, recipe='iron-gear-wheel'}} p.opened = p.cursor_stack")
        game.wait_ticks(30)
        shot(game, "0-plain")
        chord(hwnd, VK_F5)
        hover(hwnd, 1047, 580)
        hover(hwnd, 1050, 585)
        shot(game, "3-f5-hover")
        chord(hwnd, VK_F6)
        hover(hwnd, 1047, 580)
        hover(hwnd, 1052, 586)
        shot(game, "4-f5-f6-hover")
        chord(hwnd, VK_F5)
        hover(hwnd, 1047, 580)
        hover(hwnd, 1050, 585)
        shot(game, "5-f6-hover")
    finally:
        rcon.close()
        t.stop_server()
        pt.subprocess.run(["taskkill", "/PID", pt.CLIENT_PID.read_text().strip(), "/F"], capture_output=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())

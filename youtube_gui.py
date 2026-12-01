#!/usr/bin/env python3
"""A small desktop window for youtube_downloader: paste a link, press Download.

    youtube-downloader-gui            (after `pip install .`)
    python youtube_gui.py             (from a checkout)

The window has one text box for the URL, a Download button and a progress
bar. Files go to the same place the CLI uses by default - the system Downloads
folder - at the best available quality. All the real work is done by
youtube_downloader.download(); this module only drives it from a background
thread and shows its progress.
"""

from __future__ import annotations

import contextlib
import io
import os
import queue
import sys
import threading
import tkinter as tk
from pathlib import Path
from tkinter import messagebox, ttk
from typing import Any

import youtube_downloader as yd

# The Windows taskbar identity. install-program.ps1 gives the desktop shortcut
# the same value - change both together.
APP_USER_MODEL_ID = "ArisMGGR.YoutubeDownloader"

ICON_DIR = Path(__file__).resolve().parent / "assets"

# Red and black theme. Every colour the window uses is defined here and
# nowhere else.
THEME = {
    "bg": "#0d0d0d",
    "surface": "#1a1a1a",
    "border": "#2e2e2e",
    "text": "#f2f2f2",
    "text_muted": "#a0a0a0",
    "accent": "#d32f2f",
    "accent_hover": "#ff4444",
    "danger": "#ff6b6b",
    "success": "#66bb6a",
}

FONT = ("Segoe UI", 10)
FONT_TITLE = ("Segoe UI", 14, "bold")

# How often, in milliseconds, the Tk thread drains the worker's message queue.
_POLL_MS = 100


def overall_fraction(d: dict[str, Any]) -> float | None:
    """How far through the current stream a yt-dlp progress event is, 0.0 to 1.0.

    With ffmpeg present the default format downloads the video and audio
    streams one after the other, and each one reports its own 0-100%. The
    event cannot say how many streams there are: yt-dlp removes
    "requested_formats" from the copy of info_dict each stream's download is
    given. So the bar shows the current stream, and run_download() numbers
    the streams instead ("part 2") so a refilling bar is not a restart.

    Returns None when the event carries no usable byte counts (a live stream,
    or a server that sends no Content-Length).
    """
    done = d.get("downloaded_bytes")
    total = d.get("total_bytes") or d.get("total_bytes_estimate")
    if not done or not total:
        return None
    return min(max(done / total, 0.0), 1.0)


def _lines_starting(text: str, prefix: str) -> list[str]:
    """Every line of `text` that starts with `prefix`, without the prefix."""
    return [
        line[len(prefix) :].strip()
        for line in text.splitlines()
        if line.startswith(prefix)
    ]


def _last_line_starting(text: str, prefix: str) -> str | None:
    """The last line of `text` that starts with `prefix`, without the prefix."""
    found = None
    for line in text.splitlines():
        if line.startswith(prefix):
            found = line[len(prefix) :].strip()
    return found


def quality_label(value: str) -> str:
    """How a -q value appears in the quality list: "Best" or "1080p"."""
    return "Best" if value == "best" else f"{value}p"


# Display label -> the value download() takes, in the CLI's order.
QUALITY_OPTIONS = {quality_label(q): q for q in yd.QUALITY_CHOICES}


def run_download(
    url: str,
    events: queue.Queue[tuple[str, Any]],
    quality: str = "best",
    audio_only: bool = False,
) -> None:
    """Download `url`, reporting to `events`. Runs on the worker thread.

    Posts ("progress", fraction-or-None), and ("part", n) when a second or
    later stream of the same video starts - or ("part", 1) when a retry on
    another player client starts the video over. Then, if download() printed any,
    ("warnings", [message, ...]) - a missing ffmpeg, a quality cap that could
    not be met, a yt-dlp warning - and last exactly one of ("done", path) or
    ("error", message). download() writes its messages to stdout and stderr;
    they are captured here so the window can show the saved file's path, the
    reason for a failure and the warnings, and so nothing is written to a
    console that may not exist (pythonw).
    """
    # A new format_id is the next part only once the previous stream has
    # finished. One arriving while the current stream is unfinished means
    # download() gave up on it and is retrying on another player client, which
    # starts the video over from its first stream - and may pick other formats.
    part = 0
    stream: Any = None
    stream_finished = True

    def hook(d: dict[str, Any]) -> None:
        nonlocal part, stream, stream_finished
        status = d.get("status")
        if status == "downloading":
            format_id = (d.get("info_dict") or {}).get("format_id")
            if part == 0 or format_id != stream:
                previous = part
                part = part + 1 if stream_finished else 1
                stream, stream_finished = format_id, False
                if part != previous and (part > 1 or previous > 1):
                    events.put(("part", part))
            events.put(("progress", overall_fraction(d)))
        elif status == "finished":
            stream_finished = True
            events.put(("status", "Processing..."))

    out, err = io.StringIO(), io.StringIO()
    try:
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            failures = yd.download(
                urls=[url],
                output_dir=yd.default_download_dir(),
                # The CLI warns that -q is ignored with --audio-only; here the
                # quality list is disabled instead, so just don't pass it.
                quality="best" if audio_only else quality,
                audio_only=audio_only,
                progress_hooks=[hook],
            )
    except yd.DownloaderError as exc:
        events.put(("error", str(exc)))
        return
    except Exception as exc:  # Never leave the window stuck in "downloading".
        events.put(("error", f"Unexpected error: {exc}"))
        return

    warnings = _lines_starting(err.getvalue(), "Warning:")
    if warnings:
        events.put(("warnings", warnings))
    if failures:
        reason = _last_line_starting(err.getvalue(), "Failed to download ")
        events.put(("error", reason or "The download failed."))
    else:
        path = _last_line_starting(out.getvalue(), "Downloaded:")
        events.put(("done", path or "Download complete."))


class DownloaderWindow:
    """The main window: URL box, Download button, progress bar, status line."""

    def __init__(self, root: tk.Tk) -> None:
        self.root = root
        self.events: queue.Queue[tuple[str, Any]] = queue.Queue()
        self.worker: threading.Thread | None = None
        self.part = 1
        self.warnings: list[str] = []

        root.title("YouTube Downloader")
        root.configure(bg=THEME["bg"])
        root.minsize(520, 0)
        self._apply_style()

        frame = ttk.Frame(root, padding=20)
        frame.pack(fill="both", expand=True)
        frame.columnconfigure(0, weight=1)

        ttk.Label(frame, text="YouTube Downloader", style="Title.TLabel").grid(
            row=0, column=0, columnspan=2, sticky="w", pady=(0, 12)
        )

        self.url = tk.StringVar()
        self.entry = tk.Entry(
            frame,
            textvariable=self.url,
            font=FONT,
            bg=THEME["surface"],
            fg=THEME["text"],
            insertbackground=THEME["text"],
            relief="flat",
            highlightthickness=1,
            highlightbackground=THEME["border"],
            highlightcolor=THEME["accent"],
        )
        self.entry.grid(row=1, column=0, sticky="ew", ipady=6, padx=(0, 8))
        self.entry.bind("<Return>", lambda _event: self.start())
        self.entry.focus_set()

        self.button = ttk.Button(
            frame, text="Download", style="Accent.TButton", command=self.start
        )
        self.button.grid(row=1, column=1, sticky="ns")

        options = ttk.Frame(frame)
        options.grid(row=2, column=0, columnspan=2, sticky="w", pady=(12, 0))
        ttk.Label(options, text="Quality").pack(side="left", padx=(0, 8))
        self.quality = tk.StringVar(value=quality_label("best"))
        self.quality_box = ttk.Combobox(
            options,
            textvariable=self.quality,
            values=list(QUALITY_OPTIONS),
            state="readonly",
            width=8,
            font=FONT,
        )
        self.quality_box.pack(side="left", padx=(0, 20))
        self.audio_only = tk.BooleanVar(value=False)
        self.audio_check = ttk.Checkbutton(
            options,
            text="Audio only (MP3)",
            variable=self.audio_only,
            command=self._sync_options,
        )
        self.audio_check.pack(side="left")

        self.progress = ttk.Progressbar(
            frame, style="Accent.Horizontal.TProgressbar", maximum=100
        )
        self.progress.grid(row=3, column=0, columnspan=2, sticky="ew", pady=(14, 6))

        self.status = ttk.Label(
            frame, text="Paste a video link and press Download.", wraplength=480
        )
        self.status.grid(row=4, column=0, columnspan=2, sticky="w")

    def _sync_options(self) -> None:
        """Quality means nothing for audio-only, so grey it out while ticked."""
        if self.worker is not None:
            return
        self.quality_box.configure(
            state="disabled" if self.audio_only.get() else "readonly"
        )

    def _apply_style(self) -> None:
        style = ttk.Style(self.root)
        # "clam" is the built-in theme that honours custom colours on every
        # platform; the native Windows and macOS themes ignore most of them.
        style.theme_use("clam")
        style.configure("TFrame", background=THEME["bg"])
        style.configure(
            "TLabel", background=THEME["bg"], foreground=THEME["text_muted"], font=FONT
        )
        style.configure("Title.TLabel", foreground=THEME["accent"], font=FONT_TITLE)
        style.configure(
            "Accent.TButton",
            background=THEME["accent"],
            foreground=THEME["text"],
            bordercolor=THEME["accent"],
            focuscolor=THEME["accent_hover"],
            font=(FONT[0], FONT[1], "bold"),
            padding=(16, 6),
        )
        style.map(
            "Accent.TButton",
            background=[
                ("disabled", THEME["border"]),
                ("active", THEME["accent_hover"]),
            ],
            foreground=[("disabled", THEME["text_muted"])],
        )
        style.configure(
            "Accent.Horizontal.TProgressbar",
            troughcolor=THEME["surface"],
            background=THEME["accent"],
            bordercolor=THEME["border"],
            lightcolor=THEME["accent"],
            darkcolor=THEME["accent"],
            thickness=14,
        )
        style.configure(
            "TCombobox",
            fieldbackground=THEME["surface"],
            background=THEME["surface"],
            foreground=THEME["text"],
            arrowcolor=THEME["accent"],
            bordercolor=THEME["border"],
            lightcolor=THEME["surface"],
            darkcolor=THEME["surface"],
            selectbackground=THEME["surface"],
            selectforeground=THEME["text"],
        )
        style.map(
            "TCombobox",
            fieldbackground=[
                ("disabled", THEME["bg"]),
                ("readonly", THEME["surface"]),
            ],
            foreground=[("disabled", THEME["text_muted"])],
            arrowcolor=[("disabled", THEME["border"])],
            bordercolor=[("focus", THEME["accent"])],
        )
        # The drop-down list is a plain Tk listbox, styled through the option
        # database rather than ttk.
        self.root.option_add("*TCombobox*Listbox.background", THEME["surface"])
        self.root.option_add("*TCombobox*Listbox.foreground", THEME["text"])
        self.root.option_add("*TCombobox*Listbox.selectBackground", THEME["accent"])
        self.root.option_add("*TCombobox*Listbox.selectForeground", THEME["text"])
        style.configure(
            "TCheckbutton",
            background=THEME["bg"],
            foreground=THEME["text"],
            font=FONT,
            indicatorbackground=THEME["surface"],
            indicatorforeground=THEME["text"],
            focuscolor=THEME["bg"],
        )
        style.map(
            "TCheckbutton",
            background=[("active", THEME["bg"])],
            foreground=[("disabled", THEME["text_muted"])],
            indicatorbackground=[
                ("disabled", THEME["bg"]),
                ("selected", THEME["accent"]),
                ("active", THEME["border"]),
            ],
        )

    def _set_status(self, text: str, colour: str = "text_muted") -> None:
        self.status.configure(text=text, foreground=THEME[colour])

    def start(self) -> None:
        url = self.url.get().strip()
        if self.worker is not None:
            return
        if not url:
            self._set_status("Please paste a video link first.", "danger")
            return

        quality = QUALITY_OPTIONS.get(self.quality.get(), "best")
        audio_only = self.audio_only.get()

        self.button.state(["disabled"])
        self.entry.configure(state="disabled")
        self.quality_box.configure(state="disabled")
        self.audio_check.state(["disabled"])
        self.progress.configure(mode="determinate", value=0)
        self.part = 1
        self.warnings = []
        self._set_status("Starting download...", "text")

        self.worker = threading.Thread(
            target=run_download,
            args=(url, self.events, quality, audio_only),
            daemon=True,
        )
        self.worker.start()
        self.root.after(_POLL_MS, self._poll)

    def _poll(self) -> None:
        """Apply the worker's messages on the Tk thread, the only safe place."""
        finished = False
        while True:
            try:
                kind, value = self.events.get_nowait()
            except queue.Empty:
                break
            if kind == "progress":
                self._show_progress(value)
            elif kind == "part":
                self.part = value
            elif kind == "warnings":
                self.warnings = value
            elif kind == "status":
                self._set_status(value, "text")
            elif kind == "done":
                self._finish()
                self.progress.configure(value=100)
                self._set_status(f"Saved: {value}", "success")
                self.url.set("")
                finished = True
            elif kind == "error":
                self._finish()
                self.progress.configure(value=0)
                self._set_status(f"Error: {value}", "danger")
                finished = True
        if not finished:
            self.root.after(_POLL_MS, self._poll)
        elif self.warnings:
            # After the status line, so the outcome is visible behind it.
            messagebox.showwarning(
                "YouTube Downloader", "\n\n".join(self.warnings), parent=self.root
            )

    def _show_progress(self, fraction: float | None) -> None:
        if fraction is None:
            # No size known: keep the bar moving so the window does not look
            # frozen.
            if str(self.progress.cget("mode")) != "indeterminate":
                self.progress.configure(mode="indeterminate")
                self.progress.start(15)
            self._set_status(f"Downloading{self._part_label()}...", "text")
            return
        if str(self.progress.cget("mode")) != "determinate":
            self.progress.stop()
            self.progress.configure(mode="determinate")
        percent = fraction * 100
        self.progress.configure(value=percent)
        self._set_status(f"Downloading{self._part_label()}... {percent:.0f}%", "text")

    def _part_label(self) -> str:
        """ " part 2" while a video's second stream downloads, else nothing."""
        return f" part {self.part}" if self.part > 1 else ""

    def _finish(self) -> None:
        self.progress.stop()
        self.progress.configure(mode="determinate")
        self.worker = None
        self.button.state(["!disabled"])
        self.entry.configure(state="normal")
        self.audio_check.state(["!disabled"])
        self._sync_options()


def _set_app_id() -> None:
    """Give the process its own taskbar identity (Windows; before any window).

    Without it the window groups under pythonw.exe with Python's icon. The
    installer stamps the same ID on the desktop shortcut, so pinning the
    taskbar button pins the shortcut.
    """
    if sys.platform != "win32":
        return
    try:
        import ctypes

        ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID(APP_USER_MODEL_ID)
    except Exception:
        pass  # Cosmetic; the app works without it.


def _set_window_icon(root: tk.Tk) -> None:
    """Use assets/app_icon.* for the window and taskbar, when present."""
    try:
        ico = ICON_DIR / "app_icon.ico"
        if sys.platform == "win32" and ico.is_file():
            # The .ico carries every size, so the taskbar gets a crisp one.
            root.iconbitmap(default=str(ico))
        png = ICON_DIR / "app_icon.png"
        if png.is_file():
            image = tk.PhotoImage(file=str(png))
            root.iconphoto(True, image)
            root._app_icon = image  # type: ignore[attr-defined]  # Keep it alive.
    except Exception:
        pass  # A missing or unreadable icon must never stop the app.


def _put_own_scripts_on_path() -> None:
    """Let yt-dlp find tools installed into this Python's environment.

    The desktop shortcut starts venv\\Scripts\\pythonw.exe without activating
    the venv, so a Deno installed there with `pip install deno` (as the
    installer does) would not be on PATH, and yt-dlp would fall back to the
    YouTube client that offers fewer formats.
    """
    scripts = str(Path(sys.executable).parent)
    path = os.environ.get("PATH", "")
    if scripts.lower() not in (p.lower() for p in path.split(os.pathsep)):
        os.environ["PATH"] = scripts + os.pathsep + path


def main() -> None:
    """GUI entry point."""
    _set_app_id()
    _put_own_scripts_on_path()
    root = tk.Tk()
    _set_window_icon(root)
    DownloaderWindow(root)
    root.mainloop()


if __name__ == "__main__":
    main()

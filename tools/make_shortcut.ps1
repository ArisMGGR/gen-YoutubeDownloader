# Creates a Windows shortcut (.lnk). Called by install-program.ps1; not meant to be run by hand.
# Shortcuts store absolute paths, so this runs on each PC rather than being committed.
param(
    [Parameter(Mandatory)] [string] $LnkPath,
    [Parameter(Mandatory)] [string] $Target,
    [string] $Arguments = '',
    [Parameter(Mandatory)] [string] $WorkDir,
    [string] $Icon = '',
    [string] $Description = '',
    [string] $AppId = ''
)
$ErrorActionPreference = 'Stop'

$shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($LnkPath)
$shortcut.TargetPath = $Target
$shortcut.Arguments = $Arguments
$shortcut.WorkingDirectory = $WorkDir
if ($Icon) { $shortcut.IconLocation = $Icon }
$shortcut.Description = $Description
$shortcut.Save()

if (-not $AppId) { exit 0 }

# Give the shortcut the same AppUserModelID the app sets at startup, so Windows treats the
# shortcut and the running window as one app: the app's icon on the taskbar, and pinning the
# taskbar button pins this shortcut rather than python.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class ShortcutAppId {
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    struct PropertyKey { public Guid fmtid; public uint pid; }

    [StructLayout(LayoutKind.Explicit)]
    struct PropVariant {
        [FieldOffset(0)] public ushort vt;
        [FieldOffset(8)] public IntPtr ptr;
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore {
        void GetCount(out uint count);
        void GetAt(uint index, out PropertyKey key);
        void GetValue(ref PropertyKey key, out PropVariant value);
        void SetValue(ref PropertyKey key, ref PropVariant value);
        void Commit();
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    static extern void SHGetPropertyStoreFromParsingName(
        string path, IntPtr bindCtx, int flags, ref Guid riid, out IPropertyStore store);

    public static void Set(string lnkPath, string appId) {
        Guid iid = typeof(IPropertyStore).GUID;
        IPropertyStore store;
        SHGetPropertyStoreFromParsingName(lnkPath, IntPtr.Zero, 2 /* GPS_READWRITE */, ref iid, out store);
        var key = new PropertyKey { fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"), pid = 5 };
        var value = new PropVariant { vt = 31 /* VT_LPWSTR */, ptr = Marshal.StringToCoTaskMemUni(appId) };
        try {
            store.SetValue(ref key, ref value);
            store.Commit();
        } finally {
            Marshal.FreeCoTaskMem(value.ptr);
            Marshal.ReleaseComObject(store);
        }
    }
}
'@
try {
    [ShortcutAppId]::Set($LnkPath, $AppId)
} catch {
    # Not fatal: the shortcut still works, the taskbar may just show python's icon.
    Write-Warning "Could not set the shortcut's taskbar ID: $_"
}

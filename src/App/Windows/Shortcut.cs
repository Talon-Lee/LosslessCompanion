using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace LosslessCompanion.UI;

/// <summary>The entry in the Start menu. It carries the id of the app, so that a pinned icon and the running window are one in the task bar.
/// The setup program calls this; the app itself never writes shortcuts.</summary>
public static class Shortcut
{
    private static string File => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), "Lossless Companion.lnk");

    public static int Create()
    {
        // System.AppUserModel.ID
        var link = Link("Lossless Companion", "9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3", 5, Platform.AppId);
        ((System.Runtime.InteropServices.ComTypes.IPersistFile)link).Save(File, true);
        return 0;
    }

    /// <summary>A link to this program with one property set.</summary>
    internal static object Link(string description, string format, int id, string text, string arguments = "")
    {
        var exe = Environment.ProcessPath!;
        var link = (IShellLink)Activator.CreateInstance(Type.GetTypeFromCLSID(new("00021401-0000-0000-C000-000000000046"))!)!;
        link.SetPath(exe);
        link.SetWorkingDirectory(Path.GetDirectoryName(exe)!);
        link.SetIconLocation(exe, 0);
        link.SetDescription(description);
        if (arguments.Length > 0) link.SetArguments(arguments);
        var store = (IPropertyStore)link;
        var key = new PropertyKey { Format = new(format), Id = id };
        var value = new PropertyValue { Type = 31, Text = Marshal.StringToCoTaskMemUni(text) };
        try { store.SetValue(ref key, ref value); store.Commit(); }
        finally { Marshal.FreeCoTaskMem(value.Text); }
        return link;
    }

    /// <summary>What the app itself has written outside its folder for settings.</summary>
    public static int Remove()
    {
        System.IO.File.Delete(File);
        TaskbarMenu.Clear();
        Registry.CurrentUser.DeleteSubKeyTree(@"Software\Classes\AppUserModelId\" + Platform.AppId, false);
        return 0;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 4)] private struct PropertyKey { public Guid Format; public int Id; }
    [StructLayout(LayoutKind.Sequential)] private struct PropertyValue { public ushort Type, A, B, C; public nint Text, D; }

    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellLink
    {
        void GetPath(); void GetIDList(); void SetIDList(nint list); void GetDescription();
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetWorkingDirectory();
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string folder);
        void GetArguments(); void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetHotkey(); void SetHotkey(short key); void GetShowCmd(); void SetShowCmd(int show); void GetIconLocation();
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string file, int index);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string path, uint reserved);
        void Resolve(nint window, uint flags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string file);
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPropertyStore { void GetCount(out uint count); void GetAt(uint at, out PropertyKey key); void GetValue(ref PropertyKey key, out PropertyValue value); void SetValue(ref PropertyKey key, ref PropertyValue value); void Commit(); }
}

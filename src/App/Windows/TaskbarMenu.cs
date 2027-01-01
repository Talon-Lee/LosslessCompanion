using System.Runtime.InteropServices;

namespace LosslessCompanion.UI;

/// <summary>The commands in the menu of the task bar button. Windows starts the program again for each of them, and that second copy
/// passes the command on to the running one and ends.</summary>
public static class TaskbarMenu
{
    /// <summary>The argument of each command; the running copy waits for an event of the same name.</summary>
    public static readonly string[] Commands = ["--toggle", "--next", "--previous", "--exit"];
    private static string? shown;

    /// <summary>Shown only while the app runs: on a pinned icon they would have nothing to control.</summary>
    public static void Update(PlaybackStatus status, bool hasSong)
    {
        (string Argument, string Title)[] items = hasSong
            ? [("--toggle", L.T(status == PlaybackStatus.Playing ? "暫停" : "播放")), ("--next", L.T("下一首")), ("--previous", L.T("上一首")), ("--exit", L.T("結束"))]
            : [("--exit", L.T("結束"))];
        var wanted = string.Join('|', items.Select(i => i.Title));
        if (wanted == shown) return;
        shown = wanted;
        try
        {
            var list = New<IDestinationList>("77F10CF0-3DB5-4966-B520-B7C54FD35ED6");
            var tasks = New<IObjectCollection>("2D3468C1-36A7-43B6-AC24-D3F02FD9607A");
            // System.Title is the text in the menu.
            foreach (var (argument, title) in items) tasks.AddObject(Shortcut.Link(title, "F29F85E0-4FF9-1068-AB91-08002B27B3D9", 2, title, argument));
            list.SetAppID(Platform.AppId);
            var array = new Guid("92CA9DCD-5622-4BBA-A805-5E9F541BD8C9");
            list.BeginList(out _, ref array, out _);
            list.AddUserTasks(tasks);
            list.CommitList();
        }
        catch (Exception e) { Log.Error("Task bar menu", e); }
    }

    public static void Clear()
    {
        shown = null;
        try { New<IDestinationList>("77F10CF0-3DB5-4966-B520-B7C54FD35ED6").DeleteList(Platform.AppId); }
        catch (Exception e) { Log.Error("Task bar menu", e); }
    }

    private static T New<T>(string id) => (T)Activator.CreateInstance(Type.GetTypeFromCLSID(new(id))!)!;

    [ComImport, Guid("6332DEBF-87B5-4670-90C0-5E57B408A49E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDestinationList
    {
        void SetAppID([MarshalAs(UnmanagedType.LPWStr)] string id);
        void BeginList(out uint slots, ref Guid type, [MarshalAs(UnmanagedType.IUnknown)] out object removed);
        void AppendCategory(nint name, nint items);
        void AppendKnownCategory(int category);
        void AddUserTasks([MarshalAs(UnmanagedType.Interface)] IObjectCollection tasks);
        void CommitList();
        void GetRemovedDestinations(ref Guid type, out nint removed);
        void DeleteList([MarshalAs(UnmanagedType.LPWStr)] string id);
        void AbortList();
    }

    // The first two methods are those of IObjectArray, which AddUserTasks asks for.
    [ComImport, Guid("5632B1A4-E38A-400A-928A-D4CD63230295"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IObjectCollection
    {
        void GetCount(out uint count);
        void GetAt(uint at, ref Guid type, out nint item);
        void AddObject([MarshalAs(UnmanagedType.IUnknown)] object item);
        void AddFromArray(nint items);
        void RemoveObjectAt(uint at);
        void Clear();
    }
}

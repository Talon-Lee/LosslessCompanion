using System.Runtime.InteropServices;

namespace LosslessCompanion.UI;

// UI Automation of Windows (uiautomationclient.h), as far as Apple Music needs it. Every method keeps its place in the table; X.. are places not used.
[ComImport, Guid("34723aff-0c9d-49d0-9896-7ab52df8cd8a"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IUIAutomation2
{
    void X1(); void X2();
    IUIAutomationElement GetRootElement();
    IUIAutomationElement ElementFromHandle(nint window);
    void X3(); void X4(); void X5(); void X6(); void X7(); void X8(); void X9();
    IUIAutomationTreeWalker ControlViewWalker();
    void X10();
    IUIAutomationTreeWalker RawViewWalker();
    void X11(); void X12(); void X13(); void X14();
    IUIAutomationCondition CreateTrueCondition();
    void X15();
    IUIAutomationCondition CreatePropertyCondition(int property, [MarshalAs(UnmanagedType.Struct)] object value);
    void X16();
    IUIAutomationCondition CreateAndCondition(IUIAutomationCondition a, IUIAutomationCondition b);
    void Y1(); void Y2(); void Y3(); void Y4(); void Y5(); void Y6(); void Y7(); void Y8(); void Y9(); void Y10(); void Y11(); void Y12(); void Y13(); void Y14(); void Y15(); void Y16();
    void Y17(); void Y18(); void Y19(); void Y20(); void Y21(); void Y22(); void Y23(); void Y24(); void Y25(); void Y26(); void Y27(); void Y28(); void Y29(); void Y30(); void Y31(); void Y32();
    // From here on IUIAutomation2, which adds to the table of the first.
    int AutoSetFocus();
    void SetAutoSetFocus(int on);
    int ConnectionTimeout();
    void SetConnectionTimeout(int ms);
    int TransactionTimeout();
    void SetTransactionTimeout(int ms);
}

[ComImport, Guid("352ffba8-0973-437c-a61f-f64cafd81df9"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IUIAutomationCondition { }

[ComImport, Guid("4042c624-389c-4afc-a630-9df854a541fc"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IUIAutomationTreeWalker
{
    IUIAutomationElement? GetParentElement(IUIAutomationElement of);
    IUIAutomationElement? GetFirstChildElement(IUIAutomationElement of);
    IUIAutomationElement? GetLastChildElement(IUIAutomationElement of);
    IUIAutomationElement? GetNextSiblingElement(IUIAutomationElement of);
}

[ComImport, Guid("14314595-b4bc-4055-95f2-58f2e42c9855"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IUIAutomationElementArray { int Length(); IUIAutomationElement GetElement(int index); }

[ComImport, Guid("d22108aa-8ac5-49a5-837b-37bbb3d7591e"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IUIAutomationElement
{
    void SetFocus();
    void X1();
    IUIAutomationElement? FindFirst(int scope, IUIAutomationCondition condition);
    IUIAutomationElementArray? FindAll(int scope, IUIAutomationCondition condition);
    void X2(); void X3(); void X4();
    [return: MarshalAs(UnmanagedType.Struct)] object? GetCurrentPropertyValue(int property);
    void X6(); void X7(); void X8(); void X9(); void X10();
    [return: MarshalAs(UnmanagedType.IUnknown)] object? GetCurrentPattern(int pattern);
    void X11(); void X12(); void X13(); void X14();
    int ControlType();
    void X15();
    [return: MarshalAs(UnmanagedType.BStr)] string? Name();
    void X16(); void X17(); void X18(); void X19();
    int IsEnabled();
    [return: MarshalAs(UnmanagedType.BStr)] string? AutomationId();
    [return: MarshalAs(UnmanagedType.BStr)] string? ClassName();
}

[ComImport, Guid("fb377fbe-8ea6-46d5-9c73-6499642d3059"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IUIAutomationInvokePattern { void Invoke(); }

[ComImport, Guid("59213f4f-7346-49e5-b120-80555987a148"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IUIAutomationRangeValuePattern { void SetValue(double value); double Value(); int IsReadOnly(); double Maximum(); double Minimum(); }

[ComImport, Guid("88f4d42a-e881-459d-a77c-73bbbb7e02dc"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IUIAutomationScrollPattern { void Scroll(int horizontal, int vertical); void SetScrollPercent(double horizontal, double vertical); double HorizontalPercent(); double VerticalPercent(); double HorizontalView(); double VerticalView(); int CanScrollHorizontally(); int CanScrollVertically(); }

[ComImport, Guid("a8efa66a-0fda-421a-9194-38021f3578ea"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IUIAutomationSelectionItemPattern { void Select(); void AddToSelection(); void RemoveFromSelection(); int IsSelected(); }

[ComImport, Guid("6ba3d7a6-04cf-4f11-8793-a8d1cde9969f"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IUIAutomationVirtualizedItemPattern { void Realize(); }

[ComImport, Guid("94cf8058-9b8d-4ab9-8bfd-4cd0a33c8c70"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IUIAutomationTogglePattern { void Toggle(); int State(); }

/// <summary>An element in the window of another app. Used away from the interface's thread, because each question waits for the other app.</summary>
internal sealed class UiElement(IUIAutomationElement raw)
{
    public const int Button = 50000, ListItem = 50007, MenuItem = 50011, Text = 50020;
    private const int Children = 2, Descendants = 4, NameId = 30005, TypeId = 30003, AutomationIdId = 30011, ClassNameId = 30012, PositionInSet = 30152, SizeOfSet = 30153;

    private static readonly Lazy<IUIAutomation2> Shared = new(() =>
    {
        var api = (IUIAutomation2)Activator.CreateInstance(Type.GetTypeFromCLSID(new("e22ad333-b25f-460c-83d0-0581107395c9"))!)!;
        // Otherwise pressing a button in Apple Music brings its window to the front.
        api.SetAutoSetFocus(0);
        api.SetConnectionTimeout(2000);
        api.SetTransactionTimeout(4000);
        return api;
    });
    private static IUIAutomation2 Api => Shared.Value;

    public static UiElement? FromWindow(nint window) => window == 0 ? null : Try(() => new UiElement(Api.ElementFromHandle(window)));

    /// <summary>Elements vanish while a page is built, and asking one of them is an error that means "gone".</summary>
    private static T? Try<T>(Func<T?> f)
    {
        try { return f(); } catch (Exception e) when (e is COMException or InvalidCastException or TimeoutException or UnauthorizedAccessException or NullReferenceException or InvalidOperationException or ArgumentException) { return default; }
    }

    private static bool Do(Action a) => Try(() => { a(); return true; });

    public string Name => Try(raw.Name) ?? "";
    public string Id => Try(raw.AutomationId) ?? "";
    public string ClassName => Try(raw.ClassName) ?? "";
    public bool IsEnabled => Try(raw.IsEnabled) != 0;
    /// <summary>Counted from 1; 0 when it is in no list.</summary>
    public int Position => Try(() => raw.GetCurrentPropertyValue(PositionInSet)) as int? ?? 0;
    public int Total => Try(() => raw.GetCurrentPropertyValue(SizeOfSet)) as int? ?? 0;

    public UiElement? ById(string id) => Try(() => raw.FindFirst(Descendants, Api.CreatePropertyCondition(AutomationIdId, id))) is { } e ? new(e) : null;
    public List<UiElement> OfType(int type) => All(Descendants, () => Api.CreatePropertyCondition(TypeId, type));
    public List<UiElement> OfClass(string name) => All(Descendants, () => Api.CreatePropertyCondition(ClassNameId, name));
    public UiElement? Parent => Try(() => Api.ControlViewWalker().GetParentElement(raw)) is { } e ? new(e) : null;

    private List<UiElement> All(int scope, Func<IUIAutomationCondition> c)
    {
        var found = new List<UiElement>();
        if (Try(() => raw.FindAll(scope, c())) is { } a)
            for (int i = 0, n = Try(a.Length); i < n; i++) { var at = i; if (Try(() => a.GetElement(at)) is { } e) found.Add(new(e)); }
        return found;
    }

    private T? Pattern<T>(int id) where T : class => Try(() => raw.GetCurrentPattern(id) as T);
    public bool Invoke() => Pattern<IUIAutomationInvokePattern>(10000) is { } p && Do(p.Invoke);
    public bool Select() => Pattern<IUIAutomationSelectionItemPattern>(10010) is { } p && Do(p.Select);
    public bool Realize() => Pattern<IUIAutomationVirtualizedItemPattern>(10020) is { } p && Do(p.Realize);
    public bool? IsOn => Pattern<IUIAutomationTogglePattern>(10015) is { } p ? Try(p.State) == 1 : null;
    public bool SetRange(double value) => Pattern<IUIAutomationRangeValuePattern>(10003) is { } p && Do(() => p.SetValue(value));
    /// <summary>In percent of the way, with the height of the window in percent of the whole; null when everything is in view.</summary>
    public (double At, double View)? Scroll => Pattern<IUIAutomationScrollPattern>(10004) is { } p && Try(p.CanScrollVertically) != 0 ? (Try(p.VerticalPercent), Try(p.VerticalView)) : null;
    public bool ScrollTo(double percent) => Pattern<IUIAutomationScrollPattern>(10004) is { } p && Do(() => p.SetScrollPercent(-1, Math.Clamp(percent, 0, 100)));
}

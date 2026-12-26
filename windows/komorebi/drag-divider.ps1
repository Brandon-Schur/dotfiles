# Draggable dividers between tiled Komorebi windows.
#
# Komorebi v0.1.41's Grid layout has no native mouse-drag resizing, and its
# default 1px container padding leaves no grabbable gap between windows. This
# helper places small, invisible, topmost resize strips along the seams between
# adjacent tiled columns. Hovering shows the horizontal-resize cursor; dragging
# continuously updates the focused workspace's column ratios with
# `komorebic layout-ratios --columns ...`, the same mechanism used by the
# alt+left/right keyboard bindings (whkd/resize-grid.ps1).
#
# No global mouse hook is installed, so games (AoE4's RawInput in particular)
# are unaffected. Strips are hidden while a fullscreen/game process is active
# and disappear automatically when a workspace has fewer than two columns.
#
# Launched hidden by start-shell.ps1 and kept alive by watch-yasb-helpers.ps1.

$ErrorActionPreference = 'SilentlyContinue'

$script:mutex = New-Object System.Threading.Mutex($false, 'Local\KomorebiDragDivider')
if (-not $script:mutex.WaitOne(0)) { exit }

$configPath = 'C:\Users\Brandon\komorebi.json'
$defaultContainerPadding = 1
try {
    $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
    if ($null -ne $config.default_container_padding) {
        $defaultContainerPadding = [int]$config.default_container_padding
    }
} catch { }

$heartbeat = 'C:\Users\Brandon\.config\komorebi\drag-divider.heartbeat'

Add-Type -ReferencedAssemblies 'System.Windows.Forms', 'System.Drawing', 'System.Web.Extensions' -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Web.Script.Serialization;
using System.Windows.Forms;

public class DividerDragInfo
{
    public int MonitorIndex;
    public int WorkspaceIndex;
    public int AreaLeft;
    public int AreaWidth;
    public int SeamIndex;
    public double[] Ratios;
    public int SeamX;
    public int Top;
    public int Height;
    public int MonitorLeft;
}

public class DividerHandle : Form
{
    private bool _dragging;
    private DividerDragInfo _drag;
    private DateTime _lastApply = DateTime.MinValue;

    public DividerHandle()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.Magenta;
        Opacity = 0.01;
        Cursor = Cursors.SizeWE;
    }

    protected override CreateParams CreateParams
    {
        get
        {
            CreateParams cp = base.CreateParams;
            // WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST: never steals
            // focus from the tiled apps, never appears in Alt+Tab or taskbar.
            cp.ExStyle |= unchecked((int)0x08000000) | 0x00000080 | 0x00000008;
            return cp;
        }
    }

    public void SetDrag(DividerDragInfo drag)
    {
        _drag = drag;
    }

    protected override void OnMouseDown(MouseEventArgs e)
    {
        base.OnMouseDown(e);
        if (e.Button != MouseButtons.Left || _drag == null) return;
        _dragging = true;
        Capture = true;
        KomorebiDivider.EnsureWorkspaceFocused(_drag.MonitorIndex, _drag.WorkspaceIndex);
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        if (!_dragging || _drag == null) return;
        if ((DateTime.UtcNow - _lastApply).TotalMilliseconds < 30) return;
        _lastApply = DateTime.UtcNow;
        KomorebiDivider.ApplyRatio(_drag, Cursor.Position.X);
    }

    protected override void OnMouseUp(MouseEventArgs e)
    {
        base.OnMouseUp(e);
        if (!_dragging) return;
        if (_drag != null) KomorebiDivider.ApplyRatio(_drag, Cursor.Position.X);
        _dragging = false;
        Capture = false;
    }
}

public static class KomorebiDivider
{
    private const string Komorebic = @"C:\Program Files\komorebi\bin\komorebic.exe";
    private const int HitHalfWidth = 6;       // 12px-wide invisible strip centred on the seam
    private const double MinRatio = 0.10;
    private const double MaxRatio = 0.90;
    private static readonly JavaScriptSerializer Json = new JavaScriptSerializer();
    private static readonly List<DividerHandle> Handles = new List<DividerHandle>();
    private static Timer _timer;
    private static int _defaultContainerPadding = 1;
    private static string _heartbeat;

    [DllImport("user32.dll")] private static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out WinRect rect);
    [DllImport("user32.dll")] private static extern int GetWindowLong(IntPtr hWnd, int index);
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromWindow(IntPtr hWnd, uint flags);
    [DllImport("user32.dll")] private static extern bool GetMonitorInfo(IntPtr hMonitor, ref MonitorInfo info);

    [StructLayout(LayoutKind.Sequential)] private struct WinRect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct MonitorInfo
    {
        public uint cbSize;
        public WinRect rcMonitor;
        public WinRect rcWork;
        public uint dwFlags;
    }

    public static void Run(int defaultContainerPadding, string heartbeatPath)
    {
        _defaultContainerPadding = defaultContainerPadding;
        _heartbeat = heartbeatPath;
        // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2: cursor, window rects and
        // komorebic state all use the same physical coordinates on mixed-DPI monitors.
        SetProcessDpiAwarenessContext(new IntPtr(-4));

        _timer = new Timer();
        _timer.Interval = 150;
        _timer.Tick += delegate(object sender, EventArgs e) { Sync(); };
        _timer.Start();
        Sync();
        Application.Run(new ApplicationContext());
    }

    private static object Get(Dictionary<string, object> d, string key)
    {
        object value;
        return d != null && d.TryGetValue(key, out value) ? value : null;
    }

    private static int AsInt(object o, int fallback)
    {
        try { return Convert.ToInt32(o, CultureInfo.InvariantCulture); }
        catch { return fallback; }
    }

    private static double AsDouble(object o, double fallback)
    {
        try { return Convert.ToDouble(o, CultureInfo.InvariantCulture); }
        catch { return fallback; }
    }

    private static object[] AsArray(object o)
    {
        return o as object[];
    }

    private static string RunKomorebic(string args)
    {
        try
        {
            ProcessStartInfo psi = new ProcessStartInfo(Komorebic, args);
            psi.CreateNoWindow = true;
            psi.UseShellExecute = false;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = true;
            using (Process p = Process.Start(psi))
            {
                string output = p.StandardOutput.ReadToEnd();
                p.WaitForExit(2000);
                return output;
            }
        }
        catch { return ""; }
    }

    private static Dictionary<string, object> GetState()
    {
        try
        {
            ProcessStartInfo psi = new ProcessStartInfo(Komorebic, "state");
            psi.CreateNoWindow = true;
            psi.UseShellExecute = false;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = true;
            using (Process p = Process.Start(psi))
            {
                string raw = p.StandardOutput.ReadToEnd();
                p.WaitForExit(2000);
                if (string.IsNullOrWhiteSpace(raw)) return null;
                return Json.DeserializeObject(raw) as Dictionary<string, object>;
            }
        }
        catch { return null; }
    }

    // layout-ratios applies to the focused workspace only. Focus the dragged
    // workspace, but avoid churn (or pulling focus off a game) when it is already
    // the focused one.
    public static void EnsureWorkspaceFocused(int monitorIndex, int workspaceIndex)
    {
        string mon = RunKomorebic("query focused-monitor-index").Trim();
        string ws = RunKomorebic("query focused-workspace-index").Trim();
        if (mon == monitorIndex.ToString(CultureInfo.InvariantCulture) &&
            ws == workspaceIndex.ToString(CultureInfo.InvariantCulture)) return;
        RunKomorebic("focus-monitor-workspace " + monitorIndex.ToString(CultureInfo.InvariantCulture) +
                     " " + workspaceIndex.ToString(CultureInfo.InvariantCulture));
    }

    // Grid uses column_ratios[i] as a fraction of the full work-area width.
    // Column 0..N-2 get their defined ratio; the final column gets the remainder.
    public static void ApplyRatio(DividerDragInfo d, int cursorX)
    {
        double cumulative = (double)(cursorX - d.AreaLeft) / (double)d.AreaWidth;
        double prefix = 0;
        for (int i = 0; i < d.SeamIndex; i++) prefix += d.Ratios[i];
        int after = d.Ratios.Length - 1 - d.SeamIndex;
        double upper = Math.Min(MaxRatio, 0.99 - prefix - after * MinRatio);
        double ratio = cumulative - prefix;
        if (ratio < MinRatio) ratio = MinRatio;
        if (ratio > upper) ratio = upper;
        if (double.IsNaN(ratio)) return;
        d.Ratios[d.SeamIndex] = ratio;

        StringBuilder sb = new StringBuilder("layout-ratios --columns");
        for (int i = 0; i < d.Ratios.Length; i++)
        {
            sb.Append(' ');
            sb.Append(d.Ratios[i].ToString("0.000", CultureInfo.InvariantCulture));
        }
        RunKomorebic(sb.ToString());
    }

    // Never interfere with games. Returns the x-origin of the monitor hosting
    // a fullscreen/immersive window (which must not get resize strips), or
    // int.MinValue when AoE4 is active (global suppression: it uses RawInput
    // and whkd is stopped while it runs).
    private static int ImmersiveMonitorLeft()
    {
        IntPtr hWnd = GetForegroundWindow();
        if (hWnd == IntPtr.Zero) return int.MaxValue;
        uint processId;
        GetWindowThreadProcessId(hWnd, out processId);
        try
        {
            Process proc = Process.GetProcessById((int)processId);
            if (proc.ProcessName == "RelicCardinal") return int.MinValue;
        }
        catch { }

        WinRect r;
        if (!GetWindowRect(hWnd, out r)) return int.MaxValue;
        IntPtr monitor = MonitorFromWindow(hWnd, 2);
        MonitorInfo mi = new MonitorInfo();
        mi.cbSize = (uint)Marshal.SizeOf(typeof(MonitorInfo));
        if (!GetMonitorInfo(monitor, ref mi)) return int.MaxValue;
        int monW = mi.rcMonitor.Right - mi.rcMonitor.Left;
        int monH = mi.rcMonitor.Bottom - mi.rcMonitor.Top;
        if (r.Right - r.Left < monW - 8 || r.Bottom - r.Top < monH - 8) return int.MaxValue;
        int style = GetWindowLong(hWnd, -16);
        bool popup = (style & unchecked((int)0x80000000)) != 0;
        bool borderless = (style & 0x00C00000) == 0;
        if (popup || borderless || Win32.IsZoomed(hWnd)) return mi.rcMonitor.Left;
        return int.MaxValue;
    }

    private static class Win32
    {
        [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr hWnd);
    }

    private static List<DividerDragInfo> FindDividers(Dictionary<string, object> state)
    {
        List<DividerDragInfo> found = new List<DividerDragInfo>();
        if (state == null) return found;
        Dictionary<string, object> monRoot = Get(state, "monitors") as Dictionary<string, object>;
        object[] monitors = AsArray(Get(monRoot, "elements"));
        if (monitors == null) return found;

        for (int mi = 0; mi < monitors.Length; mi++)
        {
            Dictionary<string, object> mon = monitors[mi] as Dictionary<string, object>;
            Dictionary<string, object> workArea = Get(mon, "work_area_size") as Dictionary<string, object>;
            int monitorLeft = AsInt(Get(workArea, "left"), 0);
            Dictionary<string, object> wsRoot = Get(mon, "workspaces") as Dictionary<string, object>;
            object[] workspaces = AsArray(Get(wsRoot, "elements"));
            if (workspaces == null) continue;

            for (int wi = 0; wi < workspaces.Length; wi++)
            {
                Dictionary<string, object> ws = workspaces[wi] as Dictionary<string, object>;
                object[] slots = AsArray(Get(ws, "latest_layout"));
                // Only the visible workspace of each monitor has a latest_layout.
                if (slots == null || slots.Length < 2) continue;

                int padding = _defaultContainerPadding;
                object wsPadding = Get(ws, "container_padding");
                if (wsPadding != null && wsPadding != DBNull.Value)
                    padding = AsInt(wsPadding, padding);

                SortedDictionary<int, List<Dictionary<string, object>>> columns =
                    new SortedDictionary<int, List<Dictionary<string, object>>>();
                int minTop = int.MaxValue;
                int maxBottom = int.MinValue;
                foreach (object slotObj in slots)
                {
                    Dictionary<string, object> slot = slotObj as Dictionary<string, object>;
                    if (slot == null) continue;
                    int l = AsInt(Get(slot, "left"), 0);
                    int t = AsInt(Get(slot, "top"), 0);
                    int w = AsInt(Get(slot, "right"), 0);
                    int h = AsInt(Get(slot, "bottom"), 0);
                    if (!columns.ContainsKey(l)) columns[l] = new List<Dictionary<string, object>>();
                    columns[l].Add(slot);
                    if (t < minTop) minTop = t;
                    if (t + h > maxBottom) maxBottom = t + h;
                }

                int[] lefts = new int[columns.Count];
                columns.Keys.CopyTo(lefts, 0);
                if (lefts.Length < 2) continue;

                int firstWidth = AsInt(Get(columns[lefts[0]][0], "right"), 0);
                int lastSlot = lefts[lefts.Length - 1];
                int lastWidth = AsInt(Get(columns[lastSlot][0], "right"), 0);
                int areaLeft = lefts[0] - padding;
                int areaRight = lastSlot + lastWidth + padding;
                int areaWidth = areaRight - areaLeft;
                if (areaWidth <= 0) continue;

                // Current ratios (fall back to Grid's equal column widths).
                double[] ratios = new double[lefts.Length - 1];
                for (int i = 0; i < ratios.Length; i++) ratios[i] = 1.0 / lefts.Length;
                Dictionary<string, object> options = Get(ws, "layout_options") as Dictionary<string, object>;
                object[] colRatios = options != null ? AsArray(Get(options, "column_ratios")) : null;
                if (colRatios != null)
                {
                    for (int i = 0; i < colRatios.Length && i < ratios.Length; i++)
                    {
                        if (colRatios[i] != null && colRatios[i] != DBNull.Value)
                            ratios[i] = AsDouble(colRatios[i], ratios[i]);
                    }
                }

                for (int k = 0; k < lefts.Length - 1; k++)
                {
                    int seamX = lefts[k + 1] - padding;
                    DividerDragInfo info = new DividerDragInfo();
                    info.MonitorIndex = mi;
                    info.WorkspaceIndex = wi;
                    info.AreaLeft = areaLeft;
                    info.AreaWidth = areaWidth;
                    info.SeamIndex = k;
                    info.Ratios = (double[])ratios.Clone();
                    info.SeamX = seamX;
                    info.Top = minTop;
                    info.Height = maxBottom - minTop;
                    info.MonitorLeft = monitorLeft;
                    found.Add(info);
                }
            }
        }
        return found;
    }

    private static void Sync()
    {
        try
        {
            if (_heartbeat != null)
                File.WriteAllText(_heartbeat, DateTime.UtcNow.ToString("o"), Encoding.ASCII);

            int immersiveLeft = ImmersiveMonitorLeft();
            List<DividerDragInfo> all = immersiveLeft == int.MinValue
                ? new List<DividerDragInfo>()
                : FindDividers(GetState());
            List<DividerDragInfo> dividers = new List<DividerDragInfo>();
            for (int i = 0; i < all.Count; i++)
            {
                if (all[i].MonitorLeft != immersiveLeft) dividers.Add(all[i]);
            }
            while (Handles.Count < dividers.Count)
            {
                Handles.Add(new DividerHandle());
            }
            for (int i = 0; i < Handles.Count; i++)
            {
                DividerHandle h = Handles[i];
                if (i >= dividers.Count)
                {
                    h.Hide();
                    continue;
                }
                DividerDragInfo d = dividers[i];
                h.SetDrag(d);
                h.Bounds = new Rectangle(d.SeamX - HitHalfWidth, d.Top, HitHalfWidth * 2, d.Height);
                if (!h.Visible) h.Show();
            }
        }
        catch (Exception ex) { try { File.AppendAllText(Path.Combine(Path.GetDirectoryName(_heartbeat), "drag-divider.log"), DateTime.UtcNow.ToString("o") + " " + ex.ToString() + Environment.NewLine); } catch { } }
    }
}
'@ -ErrorAction Stop

[KomorebiDivider]::Run($defaultContainerPadding, $heartbeat)

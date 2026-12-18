using System;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;

namespace LogView;

public static class Program
{
    // string.GetHashCode 는 실행마다 달라서 쓰면 안 된다(창이 여러 개 뜨고 세션이 갈림)
    // 사용자(SID)와 로그인 세션마다 따로: 빠른 사용자 전환·원격 접속에서 서로 섞이지 않게
    static readonly string Id = "LogView." + Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes(
        (System.Security.Principal.WindowsIdentity.GetCurrent().User?.Value ?? Environment.UserName) + "|" +
        System.Diagnostics.Process.GetCurrentProcess().SessionId)))[..16];

    [DllImport("user32.dll")] static extern bool AllowSetForegroundWindow(int pid);

    [STAThread]
    public static int Main(string[] args)
    {
        var files = args.Where(a => !a.StartsWith("--")).Select(a => { try { return Path.GetFullPath(a); } catch { return a; } }).ToArray();

        // 이미 떠 있으면 그 창에 파일만 넘기고 끝낸다(탭으로 열림, 세션이 둘로 갈리지 않게)
        using var mutex = new Mutex(true, "Local\\" + Id, out bool first);
        if (!first)
        {
            for (int attempt = 0; attempt < 10; attempt++)
            {
                try
                {
                    AllowSetForegroundWindow(-1);
                    // 같은 사용자가 만든 통로에만 붙는다(다른 계정이 같은 이름으로 가로채지 못하게)
                    using var c = new NamedPipeClientStream(".", Id, PipeDirection.Out, PipeOptions.CurrentUserOnly);
                    c.Connect(500);
                    var data = Encoding.UTF8.GetBytes(string.Join("\n", files) + "\n");
                    c.Write(data, 0, data.Length);
                    return 0;
                }
                catch { Thread.Sleep(300); }
            }
            return 1;
        }

        var app = new Application { ShutdownMode = ShutdownMode.OnMainWindowClose };
        try { app.ThemeMode = ThemeMode.System; } catch { }   // 윈도우 11 모양, 밝게/어둡게 따라감
        var win = new MainWindow(files);
        // 윈도우 로그아웃·종료 때는 창 닫기 이벤트가 안 오므로 여기서도 보관한다
        app.SessionEnding += (_, _) => win.FlushAndSave();
        // 예상 못 한 오류: 기록하고, 저장 안 한 글을 보관하고, 알린 뒤 계속 쓴다
        app.DispatcherUnhandledException += (_, e) =>
        {
            Log(e.Exception);
            try { win.FlushAndSave(); } catch { }
            MessageBox.Show(win, "예상하지 못한 오류가 났습니다. 저장하지 않은 글은 보관했습니다.\n\n" + e.Exception.Message, "로그뷰",
                MessageBoxButton.OK, MessageBoxImage.Warning);
            e.Handled = true;
        };
        TaskScheduler.UnobservedTaskException += (_, e) => { Log(e.Exception); e.SetObserved(); };
        StartPipeServer(win);
        return app.Run(win);
    }

    static void Log(Exception ex)
    {
        try
        {
            var p = Path.Combine(Core.SessionStore.Shared.Dir, "error.log");
            File.AppendAllText(p, $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}] {ex}\n\n");
        }
        catch { }
    }

    static void StartPipeServer(MainWindow win)
    {
        Task.Run(async () =>
        {
            int failures = 0;
            while (true)
            {
                try
                {
                    // 같은 사용자만 접속할 수 있다
                    using var s = new NamedPipeServerStream(Id, PipeDirection.In, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
                    failures = 0;
                    await s.WaitForConnectionAsync();
                    using var r = new StreamReader(s, Encoding.UTF8);
                    var text = await r.ReadToEndAsync();
                    var paths = text.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
                    _ = win.Dispatcher.BeginInvoke(() => win.OpenFromOutside(paths));
                }
                // 계속 실패하면 점점 드물게(최대 30초) 다시 시도한다
                catch { failures++; await Task.Delay(Math.Min(30_000, 200 * (1 << Math.Min(failures, 8)))); }
            }
        });
    }
}

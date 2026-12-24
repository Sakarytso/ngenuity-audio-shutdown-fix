using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Runtime.Loader;
using System.Threading;
using System.Threading.Tasks;

public static class VerifyShutdown331
{
    private sealed class TestContext : AssemblyLoadContext
    {
        private readonly string directory;
        public TestContext(string directory) { this.directory = directory; }
        protected override Assembly Load(AssemblyName name)
        {
            string file = Path.Combine(directory, name.Name + ".dll");
            return File.Exists(file) ? LoadFromAssemblyPath(file) : null;
        }
    }

    private const BindingFlags Members = BindingFlags.Public | BindingFlags.NonPublic |
        BindingFlags.Instance | BindingFlags.Static;

    private static void Check(bool pass, string description)
    {
        if (!pass) throw new InvalidOperationException(description);
        Console.WriteLine("PASS: " + description);
    }

    private static object Call(object target, string name, params object[] args) =>
        target.GetType().GetMethod(name, Members).Invoke(target, args);

    private static void CheckWindow(TestContext context, Assembly app, string stock)
    {
        var splat = context.LoadFromAssemblyPath(Path.Combine(stock, "Splat.Core.dll"));
        var locator = splat.GetType("Splat.AppLocator", true);
        var appState = Activator.CreateInstance(app.GetType("HXN.Services.AppState", true));
        var contract = app.GetType("HXN.Services.IAppState", true);
        var updating = (List<ulong>)contract.GetProperty("UpdatingDevices").GetValue(appState);
        locator.GetMethods(Members).Single(m => m.Name == "RegisterConstant" && m.GetParameters().Length == 1)
            .MakeGenericMethod(contract).Invoke(null, new[] { appState });
        var window = RuntimeHelpers.GetUninitializedObject(app.GetType("HXN.Views.MainWindow", true));
        var handler = window.GetType().GetMethod("OnClosing", Members);
        var argsType = handler.GetParameters()[0].ParameterType;
        var ctor = argsType.GetConstructors(Members).Single(c => c.GetParameters().Length == 2);
        var reasonType = ctor.GetParameters()[0].ParameterType;
        bool Canceled(string reason)
        {
            var args = ctor.Invoke(new object[] { Enum.Parse(reasonType, reason), false });
            handler.Invoke(window, new[] { args });
            return (bool)argsType.GetProperty("Cancel").GetValue(args);
        }
        Check(Canceled("WindowClosing"), "Ordinary close keeps the tray app alive.");
        Check(!Canceled("OSShutdown") && !Canceled("ApplicationShutdown"), "System and application shutdown can close the main window.");
        updating.Add(1);
        Check(Canceled("OSShutdown") && Canceled("ApplicationShutdown"), "Device update veto is retained.");
    }

    public static void Run(string candidate, string stock)
    {
        var context = new TestContext(stock);
        var app = context.LoadFromAssemblyPath(candidate);
        Type session = app.GetType("NGENUITY.LocalRepair.SessionExit", true);
        var isStopping = session.GetMethod("IsStopping", Members);
        var beginExit = session.GetMethod("BeginExit", Members);
        var shell = RuntimeHelpers.GetUninitializedObject(app.GetType("HXN.App", true));
        Call(shell, "OnDesktopShutdownRequested", null, null);
        Check(!(bool)isStopping.Invoke(null, null), "A cancelable shutdown request leaves the app operational.");
        Check(app.GetType("NGENUITY.LocalRepair.BindingRetry") == null, "No 3.2.0 output-binding helper.");
        CheckWindow(context, app, stock);
        var launchers = new List<(object Launcher, SemaphoreSlim Gate, Task Tail)>();
        foreach (string name in new[] { "AudioEngine", "LightEngine", "CommunicationHub" })
        {
            var type = app.GetType("HXN.Services.Launchers." + name + "LauncherService", true);
            var launcher = RuntimeHelpers.GetUninitializedObject(type);
            var gate = new SemaphoreSlim(0, 1);
            type.GetField("_locker", Members).SetValue(launcher, gate);
            var status = type.GetField("_serviceStatus", Members);
            status.SetValue(launcher, Enum.ToObject(status.FieldType, 1));
            // Simulate process-exit callbacks already queued when the app starts exiting.
            for (int i = 0; i < 40; ++i) Call(launcher, "OnLauncherExited", null, EventArgs.Empty);
            launchers.Add((launcher, gate, gate.WaitAsync()));
        }

        var net = context.LoadFromAssemblyPath(Path.Combine(stock, "NetMQ.dll"));
        Type ipc = app.GetType("HXN.IPC.IpcClient", true);
        var disconnect = ipc.GetMethod("LocalDisconnectEndpoint", Members);
        using var socket = (IDisposable)Activator.CreateInstance(net.GetType("NetMQ.Sockets.RequestSocket", true),
            new object[] { null });
        object[] arguments = { socket, "inproc://ng-331-unused-shutdown-test" };
        bool ordinaryError = false;
        try { disconnect.Invoke(null, arguments); }
        catch (TargetInvocationException ex) when (ex.InnerException.GetType().FullName == "NetMQ.EndpointNotFoundException")
        { ordinaryError = true; }
        Check(ordinaryError, "Ordinary IPC failures remain visible outside shutdown.");
        int owners = 0;
        Parallel.For(0, 48, _ => {
            if ((bool)beginExit.Invoke(null, null)) Interlocked.Increment(ref owners);
        });
        Check(owners == 1 && (bool)isStopping.Invoke(null, null), "Only one exit handler owns shutdown cleanup.");
        Call(shell, "OnDesktopExit", null, null);
        disconnect.Invoke(null, arguments);
        Console.WriteLine("PASS: A repeated IPC disconnect is tolerated during exit.");
        foreach (var item in launchers)
        {
            var type = item.Launcher.GetType();
            item.Gate.Release();
            bool completed = item.Tail.Wait(5000);
            var status = type.GetField("_serviceStatus", Members).GetValue(item.Launcher);
            var blocked = (Task<bool>)Call(item.Launcher, "StartAsync");
            Call(item.Launcher, "OnLauncherExited", null, EventArgs.Empty);
            Check(completed && Convert.ToInt32(status) == 1 && blocked.IsCompletedSuccessfully && !blocked.Result,
                type.Name + " declined startup and drained 40 queued exit notifications.");
            item.Gate.Release();
            item.Gate.Dispose();
        }
    }
}

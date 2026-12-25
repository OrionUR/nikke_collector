using System;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;
using Microsoft.PowerShell;

[assembly: AssemblyTitle("NIKKE Collector")]
[assembly: AssemblyVersion("0.5.10.0")]
[assembly: AssemblyInformationalVersion("0.5.10")]

namespace NikkeCollector
{
    internal static class Program
    {
        private const string InstanceName = @"Local\NikkeCollector.Desktop";

        [STAThread]
        private static int Main()
        {
            try
            {
                StartupPermissions.RequireAdministrator();
                Mutex instance;
                bool first;
                try
                {
                    instance = new Mutex(false, InstanceName, out first);
                }
                catch (UnauthorizedAccessException)
                {
                    // An elevated copy may have created a marker that this process cannot open.
                    return 0;
                }
                using (instance)
                {
                    if (first)
                        RunCollector();
                }
                return 0;
            }
            catch (Exception error)
            {
                MessageBox.Show(error.Message, "NIKKE 采集器", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
        }

        private static void RunCollector()
        {
            string programDirectory = Path.GetDirectoryName(typeof(Program).Assembly.Location);
            InitialSessionState settings = InitialSessionState.CreateDefault2();
            settings.ExecutionPolicy = ExecutionPolicy.RemoteSigned;
            using (PackagedRuntime runtime = new PackagedRuntime(programDirectory))
            using (Runspace runspace = RunspaceFactory.CreateRunspace(settings))
            {
                runspace.ApartmentState = ApartmentState.STA;
                runspace.ThreadOptions = PSThreadOptions.UseCurrentThread;
                runspace.Open();
                using (PowerShell session = PowerShell.Create())
                {
                    session.Runspace = runspace;
                    session.AddCommand(runtime.Entry).AddParameter("ProgramDirectory", programDirectory);
                    session.Invoke();
                    if (session.HadErrors)
                        throw new InvalidOperationException(session.Streams.Error[0].ToString());
                }
            }
        }
    }
}

using System;
using System.IO;
using System.Reflection;

namespace NikkeCollector
{
    public sealed class PackagedRuntime : IDisposable
    {
        private const string ScriptPrefix = "NikkeCollector.Script/";
        private readonly string directory;

        public string Entry { get { return Path.Combine(directory, "NikkeCollector.ps1"); } }

        public PackagedRuntime(string programDirectory)
        {
            directory = Path.Combine(Path.GetFullPath(Path.GetTempPath()), "NikkeCollector-" + Guid.NewGuid().ToString("N"));
            try
            {
                CopyAssets(Path.Combine(programDirectory, "src"), Path.Combine(directory, "src"));
                Assembly program = typeof(PackagedRuntime).Assembly;
                foreach (string resource in program.GetManifestResourceNames())
                {
                    if (resource.StartsWith(ScriptPrefix, StringComparison.Ordinal))
                        ExtractScript(program, resource.Substring(ScriptPrefix.Length), directory);
                }
                if (!File.Exists(Entry))
                    throw new InvalidOperationException("程序内缺少采集界面脚本。");
            }
            catch
            {
                Dispose();
                throw;
            }
        }

        public static string PrepareInstaller(string payload, string stage)
        {
            // The detached installer must be able to move the new EXE after the collector exits.
            Assembly program = Assembly.Load(File.ReadAllBytes(Path.Combine(payload, "NikkeCollector.exe")));
            string directory = Path.Combine(stage, "installer");
            ExtractScript(program, "src/CollectorUpdates.ps1", directory);
            return ExtractScript(program, "src/InstallCollectorUpdate.ps1", directory);
        }

        private static string ExtractScript(Assembly program, string script, string directory)
        {
            string path = Path.Combine(directory, script.Replace('/', Path.DirectorySeparatorChar));
            using (Stream source = program.GetManifestResourceStream(ScriptPrefix + script))
            {
                if (source == null)
                    throw new InvalidOperationException("程序内缺少脚本 " + script + "。");
                Directory.CreateDirectory(Path.GetDirectoryName(path));
                using (FileStream target = File.Open(path, FileMode.CreateNew, FileAccess.Write))
                    source.CopyTo(target);
            }
            return path;
        }

        private static void CopyAssets(string source, string destination)
        {
            Directory.CreateDirectory(destination);
            var sourceDirectory = new DirectoryInfo(source);
            foreach (FileInfo file in sourceDirectory.EnumerateFiles())
            {
                if (!file.Extension.Equals(".ps1", StringComparison.OrdinalIgnoreCase) &&
                    (file.Attributes & FileAttributes.ReparsePoint) == 0)
                    file.CopyTo(Path.Combine(destination, file.Name));
            }
            foreach (DirectoryInfo child in sourceDirectory.EnumerateDirectories())
            {
                if ((child.Attributes & FileAttributes.ReparsePoint) == 0)
                    CopyAssets(child.FullName, Path.Combine(destination, child.Name));
            }
        }

        public void Dispose()
        {
            try
            {
                if (Directory.Exists(directory))
                    Directory.Delete(directory, true);
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}

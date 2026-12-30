using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Windows.Forms;

[assembly: AssemblyTitle("SecureVault Backup Tool Setup")]
[assembly: AssemblyDescription("Signed installer bootstrapper for SecureVault Backup Tool")]
[assembly: AssemblyCompany("Complex To Easy")]
[assembly: AssemblyProduct("SecureVault Backup Tool")]
[assembly: AssemblyCopyright("Copyright (c) Complex To Easy - Aarif Rashid")]
[assembly: AssemblyVersion("__FILE_VERSION__")]
[assembly: AssemblyFileVersion("__FILE_VERSION__")]
[assembly: AssemblyInformationalVersion("__APP_VERSION__")]

namespace SecureVaultSetup
{
    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            bool silent = false;
            bool allUsers = false;
            bool uninstall = false;
            string installDir = "";
            foreach (string arg in args)
            {
                string a = arg.Trim().ToLowerInvariant();
                if (a == "/s" || a == "-s" || a == "/silent" || a == "-silent") { silent = true; }
                if (a == "/allusers" || a == "-allusers" || a == "/all") { allUsers = true; }
                if (a == "/uninstall" || a == "-uninstall") { uninstall = true; }
                if (a.StartsWith("/dir=") || a.StartsWith("-dir=") || a.StartsWith("/installdir=") || a.StartsWith("-installdir="))
                {
                    int idx = arg.IndexOf('=');
                    if (idx > 0 && idx < arg.Length - 1) { installDir = arg.Substring(idx + 1).Trim('"'); }
                }
            }

            string tempDir = Path.Combine(Path.GetTempPath(), "SecureVaultSetup_" + Guid.NewGuid().ToString("N"));
            try
            {
                Directory.CreateDirectory(tempDir);
                string zipPath = Path.Combine(tempDir, "payload.zip");
                using (Stream resource = Assembly.GetExecutingAssembly().GetManifestResourceStream("payload.zip"))
                {
                    if (resource == null)
                    {
                        throw new InvalidOperationException("Installer payload is missing.");
                    }
                    using (FileStream output = File.Create(zipPath))
                    {
                        resource.CopyTo(output);
                    }
                }
                string extractDir = Path.Combine(tempDir, "payload");
                ZipFile.ExtractToDirectory(zipPath, extractDir);

                string psExe = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
                if (!File.Exists(psExe)) { psExe = "powershell.exe"; }

                string scriptName = uninstall ? "Uninstall_SecureVault.ps1" : "Install-SecureVault.ps1";
                string scriptPath = Path.Combine(extractDir, scriptName);
                if (!File.Exists(scriptPath))
                {
                    throw new FileNotFoundException("Installer script was not found in payload.", scriptPath);
                }

                string arguments = "-NoProfile -ExecutionPolicy Bypass -File \"" + scriptPath + "\"";
                if (uninstall)
                {
                    if (silent) { arguments += " -Silent"; }
                    if (allUsers) { arguments += " -AllUsers"; }
                    if (installDir.Length > 0) { arguments += " -InstallDir \"" + installDir + "\""; }
                }
                else
                {
                    arguments += " -PayloadDir \"" + extractDir + "\"";
                    if (silent) { arguments += " -Silent"; }
                    if (allUsers) { arguments += " -AllUsers"; }
                    if (installDir.Length > 0) { arguments += " -InstallDir \"" + installDir + "\""; }
                }

                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = psExe;
                psi.Arguments = arguments;
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                psi.WorkingDirectory = extractDir;
                using (Process process = Process.Start(psi))
                {
                    process.WaitForExit();
                    int code = process.ExitCode;
                    if (code != 0 && !silent)
                    {
                        MessageBox.Show(
                            "SecureVault Backup Tool setup did not complete (exit code " + code + ").",
                            "SecureVault Backup Setup",
                            MessageBoxButtons.OK,
                            MessageBoxIcon.Error);
                    }
                    else if (code == 0 && !silent && !uninstall)
                    {
                        MessageBox.Show(
                            "SecureVault Backup Tool has been installed. Open it from the Start Menu.",
                            "SecureVault Backup Setup",
                            MessageBoxButtons.OK,
                            MessageBoxIcon.Information);
                    }
                    return code;
                }
            }
            catch (Exception ex)
            {
                if (!silent)
                {
                    MessageBox.Show(
                        "SecureVault Backup Tool setup failed:\r\n" + ex.Message,
                        "SecureVault Backup Setup",
                        MessageBoxButtons.OK,
                        MessageBoxIcon.Error);
                }
                return 1;
            }
            finally
            {
                try
                {
                    if (Directory.Exists(tempDir)) { Directory.Delete(tempDir, true); }
                }
                catch { }
            }
        }
    }
}

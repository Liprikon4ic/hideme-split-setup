using System;
using System.Diagnostics;
using System.IO;

public class DiscordLauncher {
    public static void Main(string[] args) {
        try {
            string helperDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
            string helperExe = Path.Combine(helperDir, "byedpi_helper.exe");
            if (Process.GetProcessesByName("byedpi_helper").Length == 0 && File.Exists(helperExe)) {
                ProcessStartInfo hPsi = new ProcessStartInfo(helperExe);
                hPsi.WorkingDirectory = helperDir;
                hPsi.UseShellExecute = false;
                hPsi.CreateNoWindow = true;
                Process.Start(hPsi);
                System.Threading.Thread.Sleep(500);
            }

            string discordDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Discord");
            string updateExe = Path.Combine(discordDir, "Update.exe");
            ProcessStartInfo psi = new ProcessStartInfo(updateExe, "--processStart Discord.exe");
            psi.WorkingDirectory = discordDir;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.EnvironmentVariables["HTTP_PROXY"] = "http://127.0.0.1:1081";
            psi.EnvironmentVariables["HTTPS_PROXY"] = "http://127.0.0.1:1081";
            psi.EnvironmentVariables["ALL_PROXY"] = "http://127.0.0.1:1081";
            Process.Start(psi);
        } catch { }
    }
}

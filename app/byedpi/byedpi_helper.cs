using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

public class Program {
    [DllImport("wininet.dll", SetLastError = true, CharSet = CharSet.Auto)]
    private static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);

    private const int INTERNET_OPTION_PER_CONNECTION_OPTION = 75;
    private const int INTERNET_OPTION_SETTINGS_CHANGED = 39;
    private const int INTERNET_OPTION_REFRESH = 37;

    private const int INTERNET_PER_CONN_FLAGS = 1;
    private const int INTERNET_PER_CONN_AUTOCONFIG_URL = 4;

    private const int PROXY_TYPE_DIRECT = 0x00000001;
    private const int PROXY_TYPE_AUTO_PROXY_URL = 0x00000004;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Auto)]
    private struct INTERNET_PER_CONN_OPTION {
        public int dwOption;
        public INTERNET_PER_CONN_OPTION_UNION Value;
    }

    [StructLayout(LayoutKind.Explicit)]
    private struct INTERNET_PER_CONN_OPTION_UNION {
        [FieldOffset(0)]
        public int dwValue;
        [FieldOffset(0)]
        public IntPtr pszValue;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Auto)]
    private struct INTERNET_PER_CONN_OPTION_LIST {
        public int dwSize;
        public IntPtr pszConnection;
        public int dwOptionCount;
        public int dwOptionError;
        public IntPtr pOptions;
    }

    private static readonly string LogPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "helper.log");
    private static readonly object LogLock = new object();

    private static void Log(string msg) {
        try {
            lock (LogLock) {
                File.AppendAllText(LogPath, DateTime.Now.ToString("HH:mm:ss.fff") + " " + msg + "\r\n");
            }
        } catch { }
    }

    private static readonly string PacContent = @"function FindProxyForURL(url, host) {
    host = host.toLowerCase();
    if (
        dnsDomainIs(host, 'youtube.com') ||
        dnsDomainIs(host, 'googlevideo.com') ||
        dnsDomainIs(host, 'ytimg.com') ||
        dnsDomainIs(host, 'ggpht.com') ||
        dnsDomainIs(host, 'youtu.be') ||
        dnsDomainIs(host, 'youtubei.googleapis.com') ||
        dnsDomainIs(host, 'youtubeembeddedplayer.googleapis.com') ||
        dnsDomainIs(host, 'ytimg.l.google.com') ||
        dnsDomainIs(host, 'jnn-pa.googleapis.com') ||
        dnsDomainIs(host, 'wide-youtube.l.google.com') ||
        dnsDomainIs(host, 'youtube-ui.l.google.com') ||
        dnsDomainIs(host, 'storage.googleapis.com') ||
        dnsDomainIs(host, 'discord.com') ||
        dnsDomainIs(host, 'discordapp.com') ||
        dnsDomainIs(host, 'discordapp.net') ||
        dnsDomainIs(host, 'discord.media') ||
        dnsDomainIs(host, 'discord.gg') ||
        dnsDomainIs(host, 'discordcdn.com') ||
        dnsDomainIs(host, 'discordsays.com') ||
        dnsDomainIs(host, 'discordstatus.com') ||
        dnsDomainIs(host, 'discord-activities.com') ||
        dnsDomainIs(host, 'dis.gd') ||
        dnsDomainIs(host, 'betterdiscord.app') ||
        dnsDomainIs(host, 'steamstatic.com') ||
        dnsDomainIs(host, 'steamusercontent.com') ||
        dnsDomainIs(host, 'steamcommunity.com') ||
        dnsDomainIs(host, 'steampowered.com') ||
        dnsDomainIs(host, 'steamcdn-a.akamaihd.net') ||
        dnsDomainIs(host, 'calamity-overhaul.cc') ||
        dnsDomainIs(host, 'afdian.com') ||
        dnsDomainIs(host, 'wiki.gg')
    ) {
        return 'SOCKS5 127.0.0.1:1080; PROXY 127.0.0.1:1081';
    }
    return 'DIRECT';
}";

    public static void Main(string[] args) {
        bool createdNew;
        using (Mutex mutex = new Mutex(true, "Local\\ByeDPIHelperMutex", out createdNew)) {
            if (!createdNew) return;
            Log("=== Helper Started ===");
            EnsureCiadpiRunning();
            StartCiadpiWatchdog();

            TcpListener listener = new TcpListener(IPAddress.Loopback, 1081);
            listener.Start();

            SetPacUrl("http://127.0.0.1:1081/proxy.pac");

            while (true) {
                try {
                    TcpClient client = listener.AcceptTcpClient();
                    Task.Run(() => HandleClientAsync(client, 1080));
                } catch (Exception ex) {
                    Log("Accept error: " + ex.Message);
                    Thread.Sleep(100);
                }
            }
        }
    }

    private static void EnsureCiadpiRunning() {
        try {
            if (IsLoopbackListener(1080)) return;

            string dir = AppDomain.CurrentDomain.BaseDirectory;
            string exe = Path.Combine(dir, "ciadpi.exe");
            string googleList = Path.Combine(dir, "list-google.txt");
            string stunBin = Path.Combine(dir, "stun2.bin");
            if (File.Exists(exe)) {
                string cArgs = string.Format("-i 127.0.0.1 -p 1080 -I 0.0.0.0 -H \"{0}\" --split 1 --disorder 3+s --tlsrec 1+s -A none -f -1 -l \"{1}\" -t 4 -s 1 -r 1+s -a 6", googleList, stunBin);
                ProcessStartInfo psi = new ProcessStartInfo(exe, cArgs);
                psi.WorkingDirectory = dir;
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                Process.Start(psi);
                Log("Started ciadpi: " + cArgs);

                for (int i = 0; i < 15 && !IsLoopbackListener(1080); i++) Thread.Sleep(200);
                if (!IsLoopbackListener(1080)) Log("WARNING: ciadpi did not bind 127.0.0.1:1080");
            }
        } catch (Exception ex) {
            Log("Start ciadpi error: " + ex.Message);
        }
    }

    private static bool IsLoopbackListener(int port) {
        try {
            foreach (IPEndPoint ep in IPGlobalProperties.GetIPGlobalProperties().GetActiveTcpListeners()) {
                if (ep.Port == port && IPAddress.IsLoopback(ep.Address)) return true;
            }
        } catch (Exception ex) {
            Log("Listener check error: " + ex.Message);
        }
        return false;
    }

    private static void StartCiadpiWatchdog() {
        Thread t = new Thread(delegate() {
            while (true) {
                Thread.Sleep(30000);
                EnsureCiadpiRunning();
            }
        });
        t.IsBackground = true;
        t.Start();
    }

    private static void SetPacUrl(string pacUrl) {
        try {
            INTERNET_PER_CONN_OPTION[] options = new INTERNET_PER_CONN_OPTION[2];
            options[0].dwOption = INTERNET_PER_CONN_FLAGS;
            options[0].Value.dwValue = PROXY_TYPE_DIRECT | PROXY_TYPE_AUTO_PROXY_URL;

            options[1].dwOption = INTERNET_PER_CONN_AUTOCONFIG_URL;
            options[1].Value.pszValue = Marshal.StringToCoTaskMemAuto(pacUrl);

            int optSize = Marshal.SizeOf(typeof(INTERNET_PER_CONN_OPTION));
            IntPtr pOpts = Marshal.AllocCoTaskMem(optSize * options.Length);
            for (int i = 0; i < options.Length; i++) {
                IntPtr ptr = new IntPtr(pOpts.ToInt64() + i * optSize);
                Marshal.StructureToPtr(options[i], ptr, false);
            }

            INTERNET_PER_CONN_OPTION_LIST list = new INTERNET_PER_CONN_OPTION_LIST();
            list.dwSize = Marshal.SizeOf(typeof(INTERNET_PER_CONN_OPTION_LIST));
            list.pszConnection = IntPtr.Zero;
            list.dwOptionCount = options.Length;
            list.dwOptionError = 0;
            list.pOptions = pOpts;

            int listSize = Marshal.SizeOf(typeof(INTERNET_PER_CONN_OPTION_LIST));
            IntPtr pList = Marshal.AllocCoTaskMem(listSize);
            Marshal.StructureToPtr(list, pList, false);

            bool ok = InternetSetOption(IntPtr.Zero, INTERNET_OPTION_PER_CONNECTION_OPTION, pList, listSize);
            InternetSetOption(IntPtr.Zero, INTERNET_OPTION_SETTINGS_CHANGED, IntPtr.Zero, 0);
            InternetSetOption(IntPtr.Zero, INTERNET_OPTION_REFRESH, IntPtr.Zero, 0);
            Log("SetPacUrl ok=" + ok);

            Marshal.FreeCoTaskMem(options[1].Value.pszValue);
            Marshal.FreeCoTaskMem(pOpts);
            Marshal.FreeCoTaskMem(pList);
        } catch (Exception ex) {
            Log("SetPacUrl err: " + ex.Message);
        }
    }

    private static async Task<bool> ReadExactAsync(NetworkStream s, byte[] buf, int count) {
        int offset = 0;
        while (offset < count) {
            int r = await s.ReadAsync(buf, offset, count - offset);
            if (r <= 0) return false;
            offset += r;
        }
        return true;
    }

    private static async Task HandleClientAsync(TcpClient client, int socksPort) {
        using (client) {
            try {
                NetworkStream stream = client.GetStream();
                byte[] buf = new byte[8192];
                int read = await stream.ReadAsync(buf, 0, buf.Length);
                if (read <= 0) return;
                string req = Encoding.ASCII.GetString(buf, 0, read);
                string firstLine = req.Split(new string[] { "\r\n", "\n" }, StringSplitOptions.None)[0];
                string[] parts = firstLine.Split(' ');
                if (parts.Length < 2) return;

                if (parts[0] == "GET" && parts[1].StartsWith("/proxy.pac")) {
                    Log("Served /proxy.pac");
                    byte[] body = Encoding.UTF8.GetBytes(PacContent);
                    string resp = "HTTP/1.1 200 OK\r\nContent-Type: application/x-ns-proxy-autoconfig\r\nCache-Control: no-cache\r\nContent-Length: " + body.Length + "\r\nConnection: close\r\n\r\n";
                    byte[] hdr = Encoding.ASCII.GetBytes(resp);
                    await stream.WriteAsync(hdr, 0, hdr.Length);
                    await stream.WriteAsync(body, 0, body.Length);
                    return;
                }

                if (parts[0] == "CONNECT") {
                    string[] hostPort = parts[1].Split(':');
                    string targetHost = hostPort[0];
                    int targetPort = hostPort.Length > 1 ? int.Parse(hostPort[1]) : 443;
                    Log("CONNECT " + targetHost + ":" + targetPort);

                    using (TcpClient socks = new TcpClient()) {
                        await socks.ConnectAsync(IPAddress.Loopback, socksPort);
                        NetworkStream sStream = socks.GetStream();
                        await sStream.WriteAsync(new byte[] { 0x05, 0x01, 0x00 }, 0, 3);
                        byte[] gResp = new byte[2];
                        if (!await ReadExactAsync(sStream, gResp, 2) || gResp[1] != 0x00) return;

                        byte[] hostBytes = Encoding.ASCII.GetBytes(targetHost);
                        byte[] cReq = new byte[4 + 1 + hostBytes.Length + 2];
                        cReq[0] = 0x05; cReq[1] = 0x01; cReq[2] = 0x00; cReq[3] = 0x03;
                        cReq[4] = (byte)hostBytes.Length;
                        Buffer.BlockCopy(hostBytes, 0, cReq, 5, hostBytes.Length);
                        cReq[5 + hostBytes.Length] = (byte)(targetPort >> 8);
                        cReq[5 + hostBytes.Length + 1] = (byte)(targetPort & 0xFF);
                        await sStream.WriteAsync(cReq, 0, cReq.Length);

                        byte[] cHdr = new byte[4];
                        if (!await ReadExactAsync(sStream, cHdr, 4) || cHdr[1] != 0x00) {
                            byte[] errBytes = Encoding.ASCII.GetBytes("HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\nContent-Length: 0\r\n\r\n");
                            await stream.WriteAsync(errBytes, 0, errBytes.Length);
                            return;
                        }

                        int restLen = 0;
                        if (cHdr[3] == 0x01) restLen = 4 + 2;
                        else if (cHdr[3] == 0x04) restLen = 16 + 2;
                        else if (cHdr[3] == 0x03) {
                            byte[] dLen = new byte[1];
                            if (!await ReadExactAsync(sStream, dLen, 1)) return;
                            restLen = dLen[0] + 2;
                        }
                        if (restLen > 0) {
                            byte[] rest = new byte[restLen];
                            if (!await ReadExactAsync(sStream, rest, restLen)) return;
                        }

                        byte[] okBytes = Encoding.ASCII.GetBytes("HTTP/1.1 200 Connection Established\r\n\r\n");
                        await stream.WriteAsync(okBytes, 0, okBytes.Length);

                        Task t1 = stream.CopyToAsync(sStream);
                        Task t2 = sStream.CopyToAsync(stream);
                        await Task.WhenAny(t1, t2);
                    }
                }
            } catch { }
        }
    }
}

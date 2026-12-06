using System;
using System.IO;
using System.Threading;
// Test stand-in for a game. Reads "<exe name>.pgh-test.txt" next to itself:
//   append <path>|<text>   appends a line to a file (creating folders)
//   sleep <ms>
//   exit <code>
public static class DummyGame {
    public static int Main(string[] args) {
        string exe = System.Reflection.Assembly.GetExecutingAssembly().Location;
        string plan = Path.Combine(Path.GetDirectoryName(exe), Path.GetFileNameWithoutExtension(exe) + ".pgh-test.txt");
        int code = 0;
        if (!File.Exists(plan)) { Thread.Sleep(1500); return 0; }
        foreach (string raw in File.ReadAllLines(plan)) {
            string line = raw.Trim();
            if (line.StartsWith("append ")) {
                string[] p = line.Substring(7).Split('|');
                Directory.CreateDirectory(Path.GetDirectoryName(p[0]));
                File.AppendAllText(p[0], (p.Length > 1 ? p[1] : "") + Environment.NewLine);
            } else if (line.StartsWith("sleep ")) {
                Thread.Sleep(int.Parse(line.Substring(6)));
            } else if (line.StartsWith("logargs ")) {
                string lp = line.Substring(8);
                Directory.CreateDirectory(Path.GetDirectoryName(lp));
                File.WriteAllText(lp, "args=" + string.Join(" ", args) + "|cwd=" + Directory.GetCurrentDirectory() + Environment.NewLine);
            } else if (line.StartsWith("exit ")) {
                code = int.Parse(line.Substring(5));
            }
        }
        return code;
    }
}

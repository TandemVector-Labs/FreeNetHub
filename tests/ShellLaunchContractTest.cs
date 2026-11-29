using System;
using System.IO;
using System.Reflection;
public class ShellLaunchContractTest {
    static int passed=0;
    static void Yes(bool condition,string message) {
        if(!condition) throw new Exception("TEST_FAIL "+message);
        ++passed;
    }
    static void No(string[] args,string message) {
        bool rejected=false;
        try { Program.ResolveTrustedEntry(args); }
        catch(ArgumentException) { rejected=true; }
        catch(UnauthorizedAccessException) { rejected=true; }
        catch(IOException) { rejected=true; }
        Yes(rejected,message);
    }
    public static int Main(string[] args) {
        if(args.Length==1 && args[0]=="--hardlink") {
            string alias=Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"app","FreeNetHub.ps1");
            Yes((File.GetAttributes(alias)&FileAttributes.ReparsePoint)==0,
                "hardlink fixture has no ReparsePoint attribute");
            bool rejected=false;
            try { using(FileStream opened=Program.OpenPinnedLaunchFile(alias)) { } }
            catch(UnauthorizedAccessException) { rejected=true; }
            Yes(rejected,"hardlink alias rejected fail closed");
            Console.WriteLine("HARDLINK_CONTRACT_PASS "+passed+"/2");
            return 0;
        }
        if(args.Length==1 && args[0]=="--pinned-lease") {
            string appDir=Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"app");
            string target=Path.Combine(appDir,"FreeNetHub.ps1");
            using(FileStream lease=Program.OpenPinnedLaunchFile(target)) {
                bool writeDenied=false;
                try { File.WriteAllText(target,"# overwrite attempt"); }
                catch(IOException) { writeDenied=true; }
                Yes(writeDenied,"pinned source rejects write");
                bool renameDenied=false;
                try { File.Move(target,Path.Combine(appDir,"renamed.ps1")); }
                catch(IOException) { renameDenied=true; }
                Yes(renameDenied,"pinned source rejects file rename");
                bool parentRenameDenied=false;
                try { Directory.Move(appDir,appDir+"-moved"); }
                catch(IOException) { parentRenameDenied=true; }
                Yes(parentRenameDenied,"pinned source rejects parent directory rename");
            }
            Console.WriteLine("PINNED_LEASE_CONTRACT_PASS "+passed+"/3");
            return 0;
        }
        if(args.Length==1 && args[0]=="--reparse") {
            No(new string[0],"junction outside approved script rejected");
            bool refused=false;
            try { Program.ValidateLaunchTarget(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"app","FreeNetHub.ps1")); }
            catch(UnauthorizedAccessException) { refused=true; }
            Yes(refused,"rechecked launch path rejects redirected junction");
            bool leaseRefused=false;
            try {
                using(FileStream pinned=Program.OpenPinnedLaunchFile(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"app","FreeNetHub.ps1"))) { }
            } catch(UnauthorizedAccessException) { leaseRefused=true; }
            Yes(leaseRefused,"pinned launch file rejects redirected junction");
            Console.WriteLine("REPARSE_CONTRACT_TEST_PASS "+passed+"/3");
            return 0;
        }
        if(args.Length==1 && args[0]=="--cleanup-reparse") {
            bool refused=false;
            try { Program.ValidateLaunchTarget(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"cleanup-link","Uninstall-FreeNetHub.ps1")); }
            catch(UnauthorizedAccessException) { refused=true; }
            Yes(refused,"cleanup entrypoint rejects redirected junction");
            bool leaseRefused=false;
            try {
                using(FileStream pinned=Program.OpenPinnedLaunchFile(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"cleanup-link","Uninstall-FreeNetHub.ps1"))) { }
            } catch(UnauthorizedAccessException) { leaseRefused=true; }
            Yes(leaseRefused,"pinned cleanup file rejects redirected junction");
            Console.WriteLine("CLEANUP_REPARSE_CONTRACT_PASS "+passed+"/2");
            return 0;
        }
        if(args.Length==1 && args[0]=="--jobs-reparse") {
            bool refused=false;
            try { Program.RejectReparseComponents(Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"jobs-link")); }
            catch(UnauthorizedAccessException) { refused=true; }
            Yes(refused,"cleanup results directory rejects redirected junction");
            Console.WriteLine("JOBS_REPARSE_CONTRACT_PASS "+passed+"/1");
            return 0;
        }
        string root=AppDomain.CurrentDomain.BaseDirectory;
        string folder=Path.Combine(root,"app");
        Directory.CreateDirectory(folder);
        string path=Path.Combine(folder,"FreeNetHub.ps1");
        File.WriteAllText(path,"# test fixture only");
        string external=Path.Combine(root,"other.ps1");
        File.WriteAllText(external,"# not an authorized entry");
        Yes(Program.ResolveTrustedEntry(new string[0])==Path.GetFullPath(path),"implicit accepted");
        Yes(Program.ResolveTrustedEntry(new string[]{path})==Path.GetFullPath(path),"explicit accepted");
        Yes(Program.ResolveTrustedEntry(new string[]{Path.Combine(folder,".","FreeNetHub.ps1")})==Path.GetFullPath(path),"normalized accepted");
        Yes(Program.ResolveTrustedEntry(new string[]{path.ToUpperInvariant()})==Path.GetFullPath(path),"case-insensitive accepted");
        No(new string[]{external},"alternate file rejected");
        No(new string[]{Path.Combine(root,"app","..","other.ps1")},"traversal rejected");
        No(new string[]{path,"extra"},"extra arguments rejected");
        No(new string[]{""},"empty argument rejected");
        No(new string[]{path+"\" -Command Write-Output exploit"},"quote-bearing command rejected");
        No(new string[]{"C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\profile.ps1"},"external script rejected");
        var mi=typeof(Program).GetMethod("DiscoverPowerShell",BindingFlags.NonPublic|BindingFlags.Static);
        Yes(mi!=null,"PowerShell resolver present");
        string resolved=(string)mi.Invoke(null,null);
        string pf=Native.GetMachineProgramFiles();
        Yes(Directory.Exists(pf),"Windows Program Files known folder is present");
        Yes(Path.GetFullPath(resolved).StartsWith(Path.GetFullPath(Path.Combine(pf,"PowerShell"))+Path.DirectorySeparatorChar,StringComparison.OrdinalIgnoreCase),"PowerShell limited to Windows known folder");
        string oldPf=Environment.GetEnvironmentVariable("ProgramFiles");
        string oldPath=Environment.GetEnvironmentVariable("PATH");
        try {
            Environment.SetEnvironmentVariable("ProgramFiles",Path.Combine(root,"attacker-ProgramFiles"));
            Environment.SetEnvironmentVariable("PATH",Path.Combine(root,"attacker-PATH"));
            string after=(string)mi.Invoke(null,null);
            Yes(String.Equals(after,resolved,StringComparison.OrdinalIgnoreCase),"Process environment cannot redirect trusted PowerShell");
        } finally {
            Environment.SetEnvironmentVariable("ProgramFiles",oldPf);
            Environment.SetEnvironmentVariable("PATH",oldPath);
        }
        Console.WriteLine("SHELL_CONTRACT_TEST_PASS "+passed+"/14 - policy only; no launched PowerShell or UI");
        return 0;
    }
}

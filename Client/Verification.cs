using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;

namespace CmccConnect
{
    internal static class Verification
    {
        internal static int Run(Local app, string path)
        {
            var output = new Dictionary<string, object>();
            var cases = new Dictionary<string, bool>();
            try
            {
                var start = DateTimeOffset.Parse("2026-12-10T00:00:00Z",CultureInfo.InvariantCulture);
                var samples = new[] { Row(start,0,"Online"), Row(start,30,"Portal"), Row(start,36,"Portal"),
                    Row(start,45,"Online"), Row(start,210,"Online",2), Row(start,240,"Online",2) }.ToList();
                var ev = new List<Evidence>{ new Evidence { At=start.AddSeconds(36), Event="ReconnectAttempt" },
                    new Evidence { At=start.AddSeconds(45), Event="InternetRecovered" } };
                var report = new Report(start,start.AddSeconds(250),samples,ev);
                cases["AvailabilityUsesObservedIntervals"] = report.Online==70 && report.Offline==15 && report.Unknown==165 && Math.Abs(report.Coverage-.34)<.0001;
                cases["PortalEpisodeAndVerifiedRecovery"] = report.Faults.Count==1 && report.Faults[0].Seconds==15 && report.Faults[0].Verified && report.Faults[0].Attempted;
                cases["ContiguousSession"] = report.Continuous==40;
                ev.Add(new Evidence { At=start.AddSeconds(38), Event="Sleep" });
                var sleep = new Report(start,start.AddSeconds(250),samples,ev);
                cases["KnownSleepIsNotOnlineOrOffline"] = sleep.Offline==6 && sleep.Unknown==174;
                ev.Add(new Evidence { At=start.AddSeconds(150), Event="NcsiPortal", Note="synthetic" });
                ev.Add(new Evidence { At=start.AddSeconds(212), Event="NcsiInternet", Note="synthetic" });
                var legacy = new Report(start,start.AddSeconds(250),samples,ev);
                cases["OlderWindowsEvidenceHasNoCoverage"] = legacy.Faults.Any(f=>f.Kind=="NcsiPortal" && f.Seconds==62 && f.Verified) &&
                    legacy.Offline==sleep.Offline && legacy.Coverage==sleep.Coverage;
                var defaults=app.Defaults();
                cases["DefaultSettingsAndVersion"] = app.Validate(defaults)==null && defaults.Int("NormalSec")==30 && defaults.Flag("AutoRecover") && !defaults.Flag("RayRecover");
                defaults["NormalSec"]=0;cases["InvalidIntervalRejected"]=app.Validate(defaults)!=null;
                defaults["NormalSec"]=30;defaults["Version"]=20;cases["NewerSchemaRejected"]=app.Validate(defaults)!=null;
                cases["ProductionAndSyntheticSeparated"] = Sample.Read(new Dictionary<string,object>{{"Source","Observe"}})==null &&
                    Sample.Read(new Dictionary<string,object>{{"Source","Fixture"}})==null;
                var hb=Data.Read(Path.Combine(app.Runtime,"heartbeat.json"));
                output["LiveHeartbeat"] = Local.ProcessAlive(hb);
                output["LiveState"] = hb.Text("State");
                output["LiveTask"] = app.Fixture ? "Fixture" : Local.TaskStatus();
                output["RayStartAccessWin32"] = app.Fixture ? -1 : Local.RayStartAccess();
                var now=DateTimeOffset.Now;
                var live=new BackgroundData(app).Read(now.AddHours(-24),now,true);
                output["ProductionSamples"] = live.Samples.Count;
                output["ObservedRayScmEvents"] = live.Events.Count(e=>e.Event=="RayFailure");
                output["ObservedRayClientEvents"] = live.Events.Count(e=>e.Event=="RayLogin"||e.Event=="RayPeerDown"||e.Event=="RayPeerUp");
                output["NcsiPortalHistory"] = live.Events.Count(e=>e.Event=="NcsiPortal");
                output["ObservedOfflineSeconds"] = Math.Round(live.Offline,2);
                output["ObservedOnlineSeconds"] = Math.Round(live.Online,2);
                output["UnobservedSeconds"] = Math.Round(live.Unknown,2);
                output["Coverage"] = live.Coverage;
                output["InternetEpisodes"] = live.Faults.Where(f=>f.InternetEpisode||f.Kind=="NcsiPortal").Take(12)
                    .Select(f=>new { At=f.Begin.ToLocalTime().ToString("o"), f.Kind, f.Attempted, f.Verified, Seconds=Math.Round(f.Seconds,2) }).ToArray();
                var exports = new Dictionary<string,bool>();
                var directory = Path.Combine(Path.GetDirectoryName(Path.GetFullPath(path)),"verification-exports");
                Directory.CreateDirectory(directory);
                foreach (string extension in new[] {"md","json","csv"})
                {
                    string target=Path.Combine(directory,Path.GetFileNameWithoutExtension(path)+"."+extension);
                    live.Export(target);
                    string contents=File.ReadAllText(target);
                    string expected=extension=="md"?"CMCC Connect":extension=="json"?"\"Dataset\":\"Production\"":"持续秒数";
                    exports.Add(extension,contents.Contains(expected) && !Regex.IsMatch(contents,
                        @"[?&](?:wlanuserip|token|password)=|bearer\s+[a-z0-9]{10,}|cookie:\s*\S",RegexOptions.IgnoreCase));
                }
                cases["ExportFormatsAndRedaction"]=exports.Values.All(valid=>valid);
                output["Exports"]=exports;
                output["Cases"] = cases;
                Data.Write(path,output);
                return cases.Values.All(x=>x)?0:1;
            }
            catch(Exception ex)
            {
                output["ErrorType"]=ex.GetType().Name;Data.Write(path,output);return 1;
            }
        }
        private static Sample Row(DateTimeOffset start, int offset, string state, int pid=1)
        { return new Sample { At=start.AddSeconds(offset), Every=30, Pid=pid, State=state, Detail="" }; }
    }
}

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
        internal static void Stability(Local app,int hours,string path)
        {
            var now=DateTimeOffset.Now;
            var from=now.AddHours(-hours);
            var live=new BackgroundData(app).Read(from,now,true);
            var installed=Data.Read(Path.Combine(app.Root,"desktop-install.json")).Time("InstalledAt");
            string backend = Data.Read(Path.Combine(app.Runtime,"heartbeat.json")).Text("Version");
            if (backend == "") backend = live.Samples.Select(s => s.Version).LastOrDefault() ?? "";
            var samples=live.Samples.Where(s=>s.Version==backend).ToList();
            var events=live.Events.Where(e=>installed==DateTimeOffset.MinValue || e.At>=installed).ToList();
            var report=new Report(from,now,samples,events);
            var memory=samples.Where(s=>s.Memory.HasValue).Select(s=>s.Memory.Value).ToArray();
            var cpu=samples.Where(s=>s.Cpu.HasValue).Select(s=>s.Cpu.Value).ToArray();
            var threads=samples.Where(s=>s.Threads.HasValue).Select(s=>s.Threads.Value).ToArray();
            int quarter=Math.Max(1,memory.Length/4);
            long bytes=Directory.Exists(app.Runtime)?Directory.GetFiles(app.Runtime,"*.jsonl").Sum(f=>new FileInfo(f).Length):0;
            Data.Write(path,new
            {
                Version=backend, RequestedHours=hours, Checked=now.ToString("o"),
                First=samples.Count==0?null:samples[0].At.ToLocalTime().ToString("o"),
                Last=samples.Count==0?null:samples.Last().At.ToLocalTime().ToString("o"),
                ObservedWindowReached=installed!=DateTimeOffset.MinValue && installed<=from && samples.Count>1 && samples[0].At<=from.AddSeconds(60),
                Coverage=report.Coverage, ValidSeconds=report.Online+report.Offline, report.Unknown, report.Continuous,
                SampleCount=samples.Count, CpuMean=cpu.Length==0?(double?)null:cpu.Average(), CpuMax=cpu.Length==0?(double?)null:cpu.Max(),
                PrivateMax=memory.Length==0?(double?)null:memory.Max(),
                PrivateDelta=memory.Length<4?(double?)null:memory.Skip(memory.Length-quarter).Average()-memory.Take(quarter).Average(),
                PeakThreads=threads.Length==0?(double?)null:threads.Max(), WorkerInstancesObserved=samples.Select(s=>s.Pid).Distinct().Count(),
                RuntimeJsonlBytes=bytes, ProbeCount=samples.Sum(s=>s.Total), HttpBytes=samples.Sum(s=>s.HttpBytes),
                Attempts=events.Count(e=>e.Event=="ReconnectAttempt"), AttemptedWithoutObservedRecovery=report.Faults.Count(f=>f.Attempted&&!f.Verified),
                PortalCount=report.PortalCount, Takeovers=events.Count(e=>e.Event=="StoppedUnresponsiveWorker"||e.Event=="WorkerExited"),
                RayFailures=events.Count(e=>e.Event=="RayFailure"), SleepEvents=events.Count(e=>e.Event=="Sleep"),
                WakeEvents=events.Count(e=>e.Event=="Wake"), BootEvents=events.Count(e=>e.Event=="WindowsBoot")
            });
        }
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
                cases["DefaultSettingsAndVersion"] = app.Validate(defaults)==null && defaults.Int("NormalSec")==30 && defaults.Flag("AutoRecover") == (app.PortableMode == null) && !defaults.Flag("RayRecover");
                defaults["NormalSec"]=0;cases["InvalidIntervalRejected"]=app.Validate(defaults)!=null;
                defaults["NormalSec"]=30;defaults["Version"]=20;cases["NewerSchemaRejected"]=app.Validate(defaults)!=null;
                cases["ProductionAndSyntheticSeparated"] = Sample.Read(new Dictionary<string,object>{{"Source","Observe"}})==null &&
                    Sample.Read(new Dictionary<string,object>{{"Source","Fixture"}})==null;
                var mixed=new Report(start,start.AddSeconds(40),new[]{
                    Row(start,0,"WifiDisconnected"),Row(start,12,"Portal"),Row(start,21,"Online")
                }.ToList(), new List<Evidence>());
                cases["MixedOutageKeepsChronology"] = mixed.Faults.Count(f=>f.InternetEpisode)==1 && mixed.Faults[0].Group=="Mixed" &&
                    mixed.Faults[0].Transitions.Count==2 && mixed.Faults[0].Verified;
                var endOfClockJump=new[]{Row(start,0,"Online"),Row(start,30,"Online")}.ToList();
                endOfClockJump[0].ClockMs=1000;endOfClockJump[1].ClockMs=401000;
                var jump=new Report(start,start.AddSeconds(40),endOfClockJump,new List<Evidence>());
                cases["WallClockJumpIsUnobserved"] = jump.Unknown==30 && jump.Online==10;
                var beat=new Dictionary<string,object>{{"Pid",3},{"Monitoring",true},{"State","Online"}};
                var liveSample=new Dictionary<string,object>{{"Pid",3},{"Every",30},{"Source","Production"},{"At",start.ToString("o")}};
                var snapshot=new Dictionary<string,object>{{"Sample",liveSample}};
                cases["CurrentSnapshotAssociationAndAge"] = Local.SampleFresh(snapshot,beat,true,start.AddSeconds(10)) &&
                    !Local.SampleFresh(snapshot,beat,true,start.AddSeconds(601)) && !Local.SampleFresh(snapshot,beat,false,start.AddSeconds(10));
                liveSample["Pid"]=4;
                cases["PreviousWorkerSnapshotIsRejected"]=!Local.SampleFresh(snapshot,beat,true,start.AddSeconds(10));
                var task=new TaskObservation{Known=true,Enabled=true,Last=start,Result=0};
                cases["TaskExistsButGuardianStale"]=task.Describe(new Dictionary<string,object>{{"AtUtc",start.AddMinutes(-9).ToString("o")}},
                    start.AddSeconds(12),60).Contains("超时");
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

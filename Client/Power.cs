using System;
using System.Diagnostics.Eventing.Reader;
using System.Runtime.InteropServices;

namespace CmccConnect
{
    internal sealed class PowerObservation
    {
        internal DateTimeOffset Checked, Boot, Sleep, Wake;
        internal double Uptime;
        internal uint? AcSleep, DcSleep, AcHibernate, DcHibernate;
        internal static PowerObservation Read()
        {
            var observation=new PowerObservation {Checked=DateTimeOffset.Now,Uptime=GetTickCount64()/1000d};
            observation.ReadPolicy();
            observation.ReadEvents();
            return observation;
        }
        private void ReadEvents()
        {
            const string filter="*[System[(Provider[@Name='Microsoft-Windows-Kernel-General'] and EventID=12) or " +
                "(Provider[@Name='Microsoft-Windows-Kernel-Power'] and EventID=42) or " +
                "(Provider[@Name='Microsoft-Windows-Power-Troubleshooter'] and EventID=1)]]";
            try
            {
                using(var reader=new EventLogReader(new EventLogQuery("System",PathType.LogName,filter){ReverseDirection=true}))
                {
                    EventRecord e;
                    for(int i=0;i<128 && (e=reader.ReadEvent())!=null;i++)
                    using(e)
                    {
                        if(!e.TimeCreated.HasValue)continue;
                        var at=new DateTimeOffset(e.TimeCreated.Value);
                        if(e.Id==12 && Boot==DateTimeOffset.MinValue)Boot=at;
                        if(e.Id==42 && Sleep==DateTimeOffset.MinValue)Sleep=at;
                        if(e.Id==1 && Wake==DateTimeOffset.MinValue)Wake=at;
                        if(Boot!=DateTimeOffset.MinValue && Sleep!=DateTimeOffset.MinValue && Wake!=DateTimeOffset.MinValue)break;
                    }
                }
            }
            catch(EventLogException) {}
            catch(UnauthorizedAccessException) {}
        }
        private void ReadPolicy()
        {
            IntPtr memory;
            if(PowerGetActiveScheme(IntPtr.Zero,out memory)!=0 || memory==IntPtr.Zero)return;
            try
            {
                var scheme=(Guid)Marshal.PtrToStructure(memory,typeof(Guid));
                var subgroup=new Guid("238c9fa8-0aad-41ed-83f4-97be242c8f20");
                var sleep=new Guid("29f6c1db-86da-48c5-9fdb-f2b67b1f44da");
                var hibernate=new Guid("9d7815a6-7ee4-497e-8888-515a05f02364");
                AcSleep=Seconds(scheme,subgroup,sleep,true); DcSleep=Seconds(scheme,subgroup,sleep,false);
                AcHibernate=Seconds(scheme,subgroup,hibernate,true); DcHibernate=Seconds(scheme,subgroup,hibernate,false);
            }
            finally { LocalFree(memory); }
        }
        private static uint? Seconds(Guid scheme,Guid group,Guid item,bool ac)
        {
            uint seconds;
            uint code=ac?PowerReadACValueIndex(IntPtr.Zero,ref scheme,ref group,ref item,out seconds):
                PowerReadDCValueIndex(IntPtr.Zero,ref scheme,ref group,ref item,out seconds);
            return code==0?(uint?)seconds:null;
        }
        internal static string Timeout(uint? seconds)
        { return !seconds.HasValue?"未知":seconds.Value==0?"从不":Strings.Duration(seconds.Value); }
        [DllImport("kernel32.dll")] private static extern ulong GetTickCount64();
        [DllImport("kernel32.dll")] private static extern IntPtr LocalFree(IntPtr memory);
        [DllImport("powrprof.dll")] private static extern uint PowerGetActiveScheme(IntPtr user,out IntPtr scheme);
        [DllImport("powrprof.dll")] private static extern uint PowerReadACValueIndex(IntPtr user,ref Guid scheme,ref Guid sub,ref Guid setting,out uint value);
        [DllImport("powrprof.dll")] private static extern uint PowerReadDCValueIndex(IntPtr user,ref Guid scheme,ref Guid sub,ref Guid setting,out uint value);
    }
}

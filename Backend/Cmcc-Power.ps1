function New-CmccPowerRequest {
    if (-not ('Cmcc.SystemPowerRequest' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace Cmcc {
    public sealed class SystemPowerRequest : IDisposable {
        [StructLayout(LayoutKind.Sequential)]
        private struct Reason { internal uint Version, Flags; internal IntPtr Text; }
        [DllImport("kernel32.dll", SetLastError=true)] private static extern IntPtr PowerCreateRequest(ref Reason reason);
        [DllImport("kernel32.dll", SetLastError=true)] private static extern bool PowerSetRequest(IntPtr handle, int request);
        [DllImport("kernel32.dll", SetLastError=true)] private static extern bool PowerClearRequest(IntPtr handle, int request);
        [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
        private IntPtr handle;
        public SystemPowerRequest() {
            var message = Marshal.StringToHGlobalUni("CMCC Connect unattended monitoring");
            try {
                var reason = new Reason { Flags=1, Text=message };
                handle=PowerCreateRequest(ref reason);
            } finally { Marshal.FreeHGlobal(message); }
            if(handle==IntPtr.Zero || handle==new IntPtr(-1))
                throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            // PowerRequestSystemRequired requests an awake system without requesting an active display.
            if(!PowerSetRequest(handle,1)) {
                int error=Marshal.GetLastWin32Error();
                CloseHandle(handle);
                handle=IntPtr.Zero;
                throw new System.ComponentModel.Win32Exception(error);
            }
        }
        public void Dispose() {
            if(handle==IntPtr.Zero) return;
            PowerClearRequest(handle,1);
            CloseHandle(handle);
            handle=IntPtr.Zero;
        }
    }
}
'@
    }
    [Cmcc.SystemPowerRequest]::new()
}

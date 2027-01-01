param([Parameter(Mandatory=$true)][ValidateRange(1,2147483647)][int]$TargetProcessId)
$ErrorActionPreference = 'Stop'
# Query the actual BEAM process and native machine, not inherited environment
# variables or this PowerShell process's architecture. OpenProcess owns one
# query-only handle and the finally block releases that exact handle.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class BridgeNativeHost {
  [DllImport("kernel32.dll", SetLastError=true)]
  public static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
  [DllImport("kernel32.dll", SetLastError=true)]
  [return: MarshalAs(UnmanagedType.Bool)]
  public static extern bool IsWow64Process2(IntPtr process, out ushort processMachine, out ushort nativeMachine);
  [DllImport("kernel32.dll", SetLastError=true)]
  [return: MarshalAs(UnmanagedType.Bool)]
  public static extern bool CloseHandle(IntPtr handle);
}
'@
$processHandle = [BridgeNativeHost]::OpenProcess(0x1000, $false, [uint32]$TargetProcessId)
if ($processHandle -eq [IntPtr]::Zero) { throw 'native process query failed' }
try {
  [uint16]$processMachine = 0
  [uint16]$nativeMachine = 0
  if (-not [BridgeNativeHost]::IsWow64Process2($processHandle, [ref]$processMachine, [ref]$nativeMachine)) {
    throw 'native machine query failed'
  }
  if ($processMachine -ne 0) { throw 'emulated process cannot fill a native target cell' }
  $architecture = switch ($nativeMachine) {
    0x8664 { 'x86_64' }
    0xAA64 { 'aarch64' }
    default { throw 'unsupported native machine' }
  }
  @{schema='snakebridge.native-machine/1'; process_id=$TargetProcessId;
    process_machine=[int]$processMachine; native_machine=[int]$nativeMachine;
    architecture=$architecture; emulated=$false} | ConvertTo-Json -Compress
} finally {
  if (-not [BridgeNativeHost]::CloseHandle($processHandle)) { throw 'native query handle did not close' }
}

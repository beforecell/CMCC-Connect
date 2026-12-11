param([ValidateSet(24,72)][int]$Hours=24)
$root=Join-Path $env:LOCALAPPDATA 'CMCCConnect'
$runtime=Join-Path $root 'runtime'
$at=[datetimeoffset]::Now
$since=$at.AddHours(-$Hours)
$first=$null
$last=$null
$count=0
$total=0
$bytes=0
$success=0
$cpu=[Collections.Generic.List[double]]::new()
$memory=[Collections.Generic.List[double]]::new()
foreach($file in Get-ChildItem -LiteralPath $runtime -File -Filter 'samples-*.jsonl' | Sort-Object Name) {
    $date = [datetime]::MinValue
    $tag=[regex]::Match($file.Name,'^samples-(\d{8})(?:-part-\d+)?\.jsonl$').Groups[1].Value
    if (-not [datetime]::TryParseExact($tag,'yyyyMMdd',[cultureinfo]::InvariantCulture,'None',[ref]$date) -or $date -lt $since.LocalDateTime.Date) { continue }
    $bytes+=$file.Length
    foreach($line in Get-Content -LiteralPath $file.FullName -Encoding UTF8) {
        try { $item=$line | ConvertFrom-Json -ErrorAction Stop } catch { continue }
        $stamp=$item.At -as [datetimeoffset]
        if ($item.Source -ne 'Production' -or -not $stamp -or $stamp -lt $since) {continue}
        $count++
        if (-not $first -or $stamp -lt $first) {$first=$stamp}
        if (-not $last -or $stamp -gt $last) {$last=$stamp}
        if ($null -ne $item.Cpu) {$cpu.Add([double]$item.Cpu)}
        if ($null -ne $item.Memory) {$memory.Add([double]$item.Memory)}
        $total+=$item.Total
        $success+=$item.Hit
    }
}
# This readout is a checkpoint. The desktop history view evaluates coverage and outage durations.
[pscustomobject]@{
    RequestedHours=$Hours; FirstLocal=$(if($first){$first.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss zzz')})
    LatestLocal=$(if($last){$last.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss zzz')}); Samples=$count
    ObservedSpanHours=$(if($first -and $last){[math]::Round(($last-$first).TotalHours,3)})
    SampleFilesMiB=[math]::Round($bytes/1MB,3)
    ProbeResults=$total; ProbeSignatures=$success
    AverageCpuPercent=$(if($cpu.Count){[math]::Round(($cpu|Measure-Object -Average).Average,3)})
    MaxPrivateMiB=$(if($memory.Count){[math]::Round(($memory|Measure-Object -Maximum).Maximum,1)})
} | Format-List

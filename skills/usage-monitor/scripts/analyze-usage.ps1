param(
    [Parameter(Mandatory=$true)]
    [string]$CsvPath,
    [string]$DateFrom,
    [string]$DateTo,
    [switch]$Summary,
    [switch]$Daily,
    [switch]$ModelBreakdown,
    [string]$CursorApiKey
)

# Cursor published pricing (per million tokens)
$cursorRates = @{
    "cursor-grok-4.6-high"       = @{Input=2.0; CacheRead=0.5; Output=6.0}
    "cursor-grok-4.6-high-fast"  = @{Input=4.0; CacheRead=1.0; Output=12.0}
    "cursor-grok-4.5-high"       = @{Input=2.0; CacheRead=0.5; Output=6.0}
    "cursor-grok-4.5-high-fast"  = @{Input=4.0; CacheRead=1.0; Output=18.0}
    "composer-2.5-fast"          = @{Input=3.0; CacheRead=0.5; Output=15.0}
    "auto"                       = @{Input=2.0; CacheRead=0.5; Output=6.0}
}

function GetModelRate($modelName) {
    if ($cursorRates.ContainsKey($modelName)) { return $cursorRates[$modelName] }
    # For unknown models (Claude, GPT, etc.), try OpenRouter pricing
    return @{Input=3.0; CacheRead=0.3; Output=15.0}  # default estimate
}

function CostAtRates($in, $cr, $out, $rates) {
    return ($in*$rates.Input + $cr*$rates.CacheRead + $out*$rates.Output) / 1000000.0
}

function GetModelSource($modelName) {
    if ($modelName -match "^cursor-grok|^composer") { return "Cursor" }
    elseif ($modelName -match "^claude") { return "Anthropic" }
    elseif ($modelName -match "^gpt") { return "OpenAI" }
    elseif ($modelName -match "^gemini") { return "Google" }
    else { return "Other" }
}

$data = Import-Csv $CsvPath
$all = $data | Select-Object *, @{N="Dt";E={[datetime]::Parse($_.Date)}} | Sort-Object Dt

# Filter by date range
if ($DateFrom) { $all = $all | Where-Object { $_.Dt -ge [datetime]::Parse($DateFrom) } }
if ($DateTo) { $all = $all | Where-Object { $_.Dt -le [datetime]::Parse($DateTo).AddDays(1) } }

# Totals
$totIN=[long]0; $totCR=[long]0; $totOut=[long]0; $costList=0.0; $costOD=0.0
$all | ForEach-Object {
    $rin=0; $rcr=0; $rout=0
    if ($_."Input (w/o Cache Write)" -ne "") { $rin=[long]::Parse($_."Input (w/o Cache Write)") }
    if ($_."Cache Read" -ne "") { $rcr=[long]::Parse($_."Cache Read") }
    if ($_."Output Tokens" -ne "") { $rout=[long]::Parse($_."Output Tokens") }
    $totIN+=$rin; $totCR+=$rcr; $totOut+=$rout

    $rates = GetModelRate $_.Model
    $costList += CostAtRates $rin $rcr $rout $rates

    if ($_.Cost -ne "Included" -and $_.Cost -ne "" -and $_.Cost -ne "Free" -and $_.Kind -eq "On-Demand") {
        $costOD += [double]::Parse($_.Cost)
    }
}

$periodLabel = if ($DateFrom -or $DateTo) { "$DateFrom to $DateTo" } else { "$($all[-1].Dt.ToString('MMM dd')) to $($all[0].Dt.ToString('MMM dd'))" }

Write-Host "📊 Usage Report — $periodLabel"
Write-Host ""
Write-Host "Requests: $($all.Count)"
Write-Host "Input tokens (no cache): $($totIN.ToString('N0'))"
Write-Host "Cache read tokens:       $($totCR.ToString('N0'))"
Write-Host "Output tokens:           $($totOut.ToString('N0'))"
Write-Host "Total tokens:            $(($totIN+$totCR+$totOut).ToString('N0'))"
Write-Host ""
Write-Host "Cost at published rates: `$$($costList.ToString('N2'))"
Write-Host "On-demand charged:       `$$($costOD.ToString('N2'))"
$cacheSavings = ($totCR * 0.01) / 1000000.0  # placeholder — actual savings depend on model
Write-Host ""

# Model breakdown
if ($ModelBreakdown -or $Summary) {
    Write-Host "── Model breakdown ──"
    $all | Group-Object Model | Sort-Object Name | ForEach-Object {
        $m = $_.Name; $cnt = $_.Count
        $rin=[long]0; $rcr=[long]0; $rout=[long]0; $mc=0.0
        $_.Group | ForEach-Object {
            if ($_."Input (w/o Cache Write)" -ne "") { $rin+=[long]::Parse($_."Input (w/o Cache Write)") }
            if ($_."Cache Read" -ne "") { $rcr+=[long]::Parse($_."Cache Read") }
            if ($_."Output Tokens" -ne "") { $rout+=[long]::Parse($_."Output Tokens") }
        }
        $rates = GetModelRate $m
        $source = GetModelSource $m
        $mc = CostAtRates $rin $rcr $rout $rates
        Write-Host ("  {0,-33} {1,4} req | {2,10:N0} tokens | `${3,6:N2} | {4}" -f $m, $cnt, ($rin+$rcr+$rout), $mc, $source)
    }
}

# Daily breakdown
if ($Daily -or $Summary) {
    Write-Host ""
    Write-Host "── Daily breakdown ──"
    Write-Host ("{0,-9} {1,5} {2,10} {3,10} {4,9} {5,10}" -f "Date","#Req","INoCache","CacheRd","Output","Cost")
    $all | Group-Object @{E={$_.Dt.ToString("MMM dd")}} | Sort-Object Name | ForEach-Object {
        $date = $_.Name; $reqs = $_.Count; $dailyCost=0.0
        $rin=[long]0; $rcr=[long]0; $rout=[long]0
        $_.Group | ForEach-Object {
            if ($_."Input (w/o Cache Write)" -ne "") { $rin+=[long]::Parse($_."Input (w/o Cache Write)") }
            if ($_."Cache Read" -ne "") { $rcr+=[long]::Parse($_."Cache Read") }
            if ($_."Output Tokens" -ne "") { $rout+=[long]::Parse($_."Output Tokens") }
            $rates = GetModelRate $_.Model
            if ($_.Cost -ne "Included" -and $_.Cost -ne "" -and $_.Cost -ne "Free" -and $_.Kind -eq "On-Demand") {
                $dailyCost += [double]::Parse($_.Cost)
            } else {
                $dailyCost += CostAtRates $rin $rcr $rout $rates
            }
        }
        Write-Host ("{0,-9} {1,5} {2,10:N0} {3,10:N0} {4,9:N0} {5,10:N2}" -f $date,$reqs,$rin,$rcr,$rout,$dailyCost)
    }
}

# Cache savings for each model
if ($Summary) {
    Write-Host ""
    Write-Host "── Cache savings ──"
    $all | Group-Object Model | ForEach-Object {
        $m = $_.Name; $rcr=[long]0; $rin=[long]0
        $_.Group | ForEach-Object {
            if ($_."Cache Read" -ne "") { $rcr+=[long]::Parse($_."Cache Read") }
            if ($_."Input (w/o Cache Write)" -ne "") { $rin+=[long]::Parse($_."Input (w/o Cache Write)") }
        }
        $rates = GetModelRate $m
        $savings = ($rcr * ($rates.Input - $rates.CacheRead)) / 1000000.0
        if ($savings -gt 0.01) {
            Write-Host ("  {0}: `${1:N2} saved from cache ({2:N0} cache reads)" -f $m, $savings, $rcr)
        }
    }
}
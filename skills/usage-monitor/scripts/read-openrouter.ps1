param(
    [string]$ApiKey,
    [string]$EndDate,
    [int]$Limit = 50
)

if (-not $ApiKey) {
    Write-Host "❌ OpenRouter API key required. Set via -ApiKey or OPENROUTER_API_KEY env var."
    exit 1
}

$headers = @{
    "Authorization" = "Bearer $ApiKey"
    "Content-Type" = "application/json"
}

# Get key info (limits and remaining credits)
try {
    $keyResp = Invoke-RestMethod -Uri "https://openrouter.ai/api/v1/auth/key" -Headers $headers -Method Get
    Write-Host "📊 OpenRouter Account"
    Write-Host "  Credits used: `$$($keyResp.data.limits.usage)" / "$($keyResp.data.limits.max_usage) limit"
    Write-Host "  Key label: $($keyResp.data.label)"
    Write-Host ""
} catch {
    Write-Host "❌ Failed to read OpenRouter key info: $_"
}

# Get usage history
$usageParams = @{ limit = $Limit }
if ($EndDate) { $usageParams.end_date = $EndDate }

try {
    $usageResp = Invoke-RestMethod -Uri "https://openrouter.ai/api/v1/usage" -Headers $headers -Method Get -Body $usageParams
    Write-Host "── Recent usage ──"
    $usageResp.data | ForEach-Object {
        Write-Host ("  {0} | {1,-30} | +{2,7} in / +{3,5} out | `${4,7:N4}" -f $_.created_at, $_.model, $_.usage.prompt_tokens, $_.usage.completion_tokens, $_.usage.total_cost)
    }
    $total = ($usageResp.data | Measure-Object -Property usage.total_cost -Sum).Sum
    Write-Host ""
    Write-Host "  Total in this batch: `$$($total.ToString('N4'))"
} catch {
    Write-Host "❌ Failed to read OpenRouter usage: $_"
}
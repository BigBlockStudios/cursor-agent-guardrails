param(
    [Parameter(Mandatory=$true)]
    [string]$TranscriptPath,
    [string]$RulesDir,
    [string]$SkillsDir,
    [int]$ExchangeTarget = -1,
    [switch]$Full,
    [switch]$OverheadOnly,
    [string]$ModelRate = "grok-4.6"
)

$rates = @{
    "grok-4.6"      = @{Input=2.0;  Output=6.0}
    "grok-4.6-fast" = @{Input=4.0;  Output=12.0}
    "grok-4.5"      = @{Input=2.0;  Output=6.0}
    "grok-4.5-fast" = @{Input=4.0;  Output=18.0}
}

$rate = $rates[$ModelRate]
if (-not $rate) { $rate = $rates["grok-4.6"] }

# Estimate tokens from string length (rough: ~4 chars per token)
function TokenCount($text) { return [int][math]::Ceiling($text.Length / 4) }
function Cost($tokens, $perM) { return [math]::Round($tokens * $perM / 1000000.0, 4) }

# Load transcript
$lines = Get-Content $TranscriptPath
$events = $lines | ForEach-Object { $_ | ConvertFrom-Json -ErrorAction SilentlyContinue } | Where-Object { $_ -ne $null }

# Load active rules
$loadedRules = @()
if ($RulesDir -and (Test-Path $RulesDir)) {
    $loadedRules = Get-ChildItem "$RulesDir\*.mdc" | Where-Object {
        $content = Get-Content $_.FullName -Raw
        $content -match "alwaysApply: true"
    }
}

# Load active skills
$loadedSkills = @()
if ($SkillsDir -and (Test-Path $SkillsDir)) {
    $loadedSkills = Get-ChildItem "$SkillsDir\*\SKILL.md"
}

Write-Host "━━━ Request Analysis ━━━"
Write-Host "Transcript: $TranscriptPath"
Write-Host "Model: $ModelRate (`$$($rate.Input)/M in, `$$($rate.Output)/M out)"
Write-Host ""

# Track per-exchange totals
$exchangeIdx = 0
$allExchanges = @()

# Group events into exchanges (user_message + following assistant_message)
$i = 0
while ($i -lt $events.Count) {
    $ev = $events[$i]
    if ($ev.type -eq "user_message") {
        $exch = @{ UserMessage=$ev; AssistantMessage=$null; ToolCalls=@(); Tools=@(); Index=$exchangeIdx }
        $exchangeIdx++
        $j = $i + 1
        while ($j -lt $events.Count -and $events[$j].type -ne "user_message") {
            if ($events[$j].type -eq "assistant_message") { $exch.AssistantMessage = $events[$j] }
            if ($events[$j].type -eq "tool_call") { $exch.ToolCalls += $events[$j] }
            if ($events[$j].type -eq "tool_result") { $exch.Tools += $events[$j] }
            $j++
        }
        $allExchanges += $exch
        $i = $j
    } else { $i++ }
}

Write-Host "$($allExchanges.Count) exchanges found"
Write-Host ""

# System prompt baseline
$sysPromptTokens = 2000
$sysPromptCost = Cost $sysPromptTokens $rate.Input

# Rule costs
$ruleTokens = 0
$loadedRules | ForEach-Object { $ruleTokens += (Get-Content $_.FullName -Raw).Length / 4 -replace ',', ''; $ruleTokens = [int][math]::Ceiling([double]::Parse($_)) }
# simplified: 400 per rule
$ruleTokens = $loadedRules.Count * 400
$ruleCost = Cost $ruleTokens $rate.Input

# Skill costs
$skillTokens = 0
$loadedSkills | ForEach-Object { $skillTokens += 500 }  # ~500 tokens per loaded skill
$skillCost = Cost $skillTokens $rate.Input

$baseOverheadPerExch = $sysPromptTokens + $ruleTokens + $skillTokens
$baseOverheadCost = $sysPromptCost + $ruleCost + $skillCost

Write-Host "── Session overhead (per exchange) ──"
Write-Host "System prompt:      $sysPromptTokens tokens  (`$$sysPromptCost)"
Write-Host "AlwaysApply rules:  $ruleTokens tokens  (`$$ruleCost) — $($loadedRules.Count) rules"
Write-Host "Loaded skills:      $skillTokens tokens  (`$$skillCost) — $($loadedSkills.Count) skills"
Write-Host ""

# Process each exchange
foreach ($exch in $allExchanges) {
    if ($ExchangeTarget -ge 0 -and $exch.Index -ne $ExchangeTarget) { continue }

    Write-Host "━━━ Exchange $($exch.Index) ━━━"

    $userText = if ($exch.UserMessage) { $exch.UserMessage.content } else { "" }
    $userTokens = TokenCount $userText
    $userCost = Cost $userTokens $rate.Input

    $assistantText = if ($exch.AssistantMessage) { $exch.AssistantMessage.content } else { "" }
    $outputTokens = TokenCount $assistantText
    $outputCost = Cost $outputTokens $rate.Output

    $toolCallTokens = 0
    $toolResultTokens = 0
    $toolCallCost = 0.0
    $toolResultCost = 0.0

    $exch.ToolCalls | ForEach-Object {
        $tc = $_ | ConvertFrom-Json -ErrorAction SilentlyContinue
        if ($tc -and $tc.arguments) { $t = TokenCount ($tc.arguments | ConvertTo-Json -Compress); $toolCallTokens += $t; $toolCallCost += Cost $t $rate.Input }
    }
    $exch.Tools | ForEach-Object {
        $tr = $_ | ConvertFrom-Json -ErrorAction SilentlyContinue
        if ($tr -and $tr.content) { $t = TokenCount $tr.content; $toolResultTokens += $t; $toolResultCost += Cost $t $rate.Input }
    }

    # Estimate conversation history (all prior exchanges up to this one)
    $historyTokens = 0
    foreach ($prev in $allExchanges[0..($exch.Index)]) {
        if ($prev.Index -eq $exch.Index) { break }  # only prior
        $prevUser = if ($prev.UserMessage) { $prev.UserMessage.content } else { "" }
        $prevAsst = if ($prev.AssistantMessage) { $prev.AssistantMessage.content } else { "" }
        $historyTokens += TokenCount $prevUser + TokenCount $prevAsst
    }
    $historyCost = Cost $historyTokens $rate.Input

    # Attached files: look for "attached_files" or "context" in user message
    $attachedTokens = 0
    $attachedFiles = @()
    if ($exch.UserMessage -and $exch.UserMessage.context) {
        foreach ($ctx in $exch.UserMessage.context) {
            if ($ctx.type -eq "file" -and $ctx.content) {
                $t = TokenCount $ctx.content
                $attachedTokens += $t
                $attachedFiles += @{Name=$ctx.path -replace '^.*\\', ''; Tokens=$t}
            }
            # Also check for source-attachedFile entries
            if ($ctx.sourceAttachedFiles) {
                foreach ($f in $ctx.sourceAttachedFiles) {
                    $attachedFiles += @{Name=$f.fileName; Tokens=0}
                }
            }
        }
    }
    $attachedCost = Cost $attachedTokens $rate.Input

    # Total input
    $totalInputTokens = $sysPromptTokens + $ruleTokens + $skillTokens + $userTokens + $historyTokens + $attachedTokens + $toolCallTokens + $toolResultTokens
    $totalInputCost = Cost $totalInputTokens $rate.Input

    Write-Host ""
    Write-Host "Input breakdown:"
    Write-Host "  System prompt + rules + skills:  $baseOverheadPerExch tokens  (`$$baseOverheadCost) — baseline per exchange"
    Write-Host "  User instructions:                $userTokens tokens  (`$$userCost)"
    if ($attachedTokens -gt 0) {
        Write-Host "  Attached files:                   $attachedTokens tokens  (`$$attachedCost)"
        $attachedFiles | ForEach-Object { Write-Host "    └ $($_.Name): $($_.Tokens) tokens  (`$$(Cost $_.Tokens $rate.Input))" }
    }
    if ($toolCallTokens -gt 0) { Write-Host "  Tool calls (arguments):            $toolCallTokens tokens  (`$$toolCallCost)" }
    if ($toolResultTokens -gt 0) { Write-Host "  Tool results:                      $toolResultTokens tokens  (`$$toolResultCost)" }
    Write-Host "  Conversation history:              $historyTokens tokens  (`$$historyCost) — $($exch.Index) prior exchanges"
    Write-Host "  ────────────────────────────────────────────────"
    Write-Host "  Total input:                      $totalInputTokens tokens  (`$$totalInputCost)"
    Write-Host "  Output generated:                 $outputTokens tokens  (`$$outputCost)"
    Write-Host "  ────────────────────────────────────────────────"
    Write-Host "  Combined cost per exchange:       `$$([math]::Round($totalInputCost + $outputCost, 4))"
    Write-Host ""

    # Overhead flags
    if (-not $OverheadOnly -or $Full) {
        Write-Host "Overhead flags:"
        $flagged = $false
        if ($historyTokens -gt $userTokens * 10 -and $userTokens -gt 50) {
            Write-Host "  ⚠️  Conversation history ($historyTokens tokens) is $([math]::Round($historyTokens / $userTokens, 1))x larger than user message — consider new thread"
            $flagged = $true
        }
        if ($attachedTokens -gt 0) {
            Write-Host "  ⚠️  Attached files added $attachedTokens tokens ($($attachedFiles.Count) files)"
            $flagged = $true
        }
        if ($ruleTokens -gt 0 -and $exch.AssistantMessage -and $exch.AssistantMessage.content) {
            # Check if rules content was actually used — proxy: does response reference any rule topics?
            $rulesReferenced = $false
            $loadedRules | ForEach-Object {
                $name = $_.BaseName
                $shortName = $name -replace '\.mdc', ''
                if ($assistantText -match [regex]::Escape($shortName)) { $rulesReferenced = $true }
            }
            if (-not $rulesReferenced) {
                Write-Host "  ⚠️  $($loadedRules.Count) alwaysApply rules loaded ($ruleTokens tokens) but none referenced in response"
                $flagged = $true
            }
        }
        if (-not $flagged) { Write-Host "  None detected" }
    }

    Write-Host ""
}

# Session total
Write-Host ""
Write-Host "── Session summary ──"
$totalInput = 0; $totalOutput = 0; $totalCost = 0.0
foreach ($exch in $allExchanges) {
    $ut = TokenCount ($exch.UserMessage.content -or "")
    $ot = TokenCount ($exch.AssistantMessage.content -or "")
    $totalInput += $sysPromptTokens + $ruleTokens + $skillTokens + $ut
    $totalOutput += $ot
}
$totalCost = Cost $totalInput $rate.Input + Cost $totalOutput $rate.Output
Write-Host "$($allExchanges.Count) exchanges"
Write-Host "Total input tokens:  $totalInput"
Write-Host "Total output tokens: $totalOutput"
Write-Host "Total estimated cost: `$$([math]::Round($totalCost, 4))"
Write-Host "Avg cost per exchange: `$$([math]::Round($totalCost / $allExchanges.Count, 4))"
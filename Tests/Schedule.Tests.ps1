#Requires -Version 5.1

Describe 'Scheduling, missed-run detection and conditions (ADV-12)' {
    BeforeEach {
        . (Join-Path $PSScriptRoot 'TestHarness.ps1')
        Initialize-SecureVaultTests
    }

    AfterEach {
        Remove-SecureVaultTestTempDirs
    }

    Context 'Runtime conditions and quiet-time validation' {
        It 'Test-RuntimeBackupConditions returns a consistent result shape' {
            Set-SecureVaultTestStub -Name 'Get-CimInstance' -Body {
                [CmdletBinding()]
                param([string]$ClassName)
                return @()
            }

            $default = Test-RuntimeBackupConditions
            Assert-True $default.Met
            Assert-Equal '' $default.Reason
            Assert-False $default.OnBattery
            Assert-True $default.NetworkAvailable

            $net = Test-RuntimeBackupConditions -RequireNetwork $true
            if ($net.NetworkAvailable) {
                Assert-True $net.Met
                Assert-Equal '' $net.Reason
            } else {
                Assert-False $net.Met
                Assert-Match $net.Reason 'no network connection available'
            }

            $ac = Test-RuntimeBackupConditions -RequireACPower $true
            if ($ac.OnBattery) {
                Assert-False $ac.Met
                Assert-Match $ac.Reason 'on battery power \(AC power required\)'
            } else {
                Assert-True $ac.Met
                Assert-Equal '' $ac.Reason
            }

            $both = Test-RuntimeBackupConditions -RequireACPower $true -RequireNetwork $true
            if ($both.OnBattery -and -not $both.NetworkAvailable) {
                Assert-Match $both.Reason 'on battery power.*; no network connection'
            }
        }

        It 'Test-QuietTimeValue accepts HH:mm values and rejects invalid input' {
            Assert-True (Test-QuietTimeValue -Value '22:00')
            Assert-True (Test-QuietTimeValue -Value '07:05')
            Assert-True (Test-QuietTimeValue -Value '7:05')
            Assert-True (Test-QuietTimeValue -Value '23:59')
            Assert-False (Test-QuietTimeValue -Value '24:00')
            Assert-False (Test-QuietTimeValue -Value '12:60')
            Assert-False (Test-QuietTimeValue -Value '12')
            Assert-False (Test-QuietTimeValue -Value '')
            Assert-False (Test-QuietTimeValue -Value 'abc')
            Assert-False (Test-QuietTimeValue -Value $null)
        }
    }

    Context 'Schedule conflict/overlap warnings' {
        It 'reports same-vault conflicts and same-vault/different-vault overlaps within the window' {
            $ref = [datetime]'2027-01-03 00:00:00'
            $schedules = @(
                [PSCustomObject]@{ TaskName = 'A'; Profile = 'Work'; VaultId = 'primary'; State = 'Ready'; IntervalDays = 1; RunTime = '02:00'; NextRunTime = [datetime]'2027-01-03 02:00:00' },
                [PSCustomObject]@{ TaskName = 'B'; Profile = 'Work'; VaultId = 'primary'; State = 'Ready'; IntervalDays = 1; RunTime = '02:00'; NextRunTime = [datetime]'2027-01-03 02:00:00' },
                [PSCustomObject]@{ TaskName = 'C'; Profile = 'Work'; VaultId = 'primary'; State = 'Ready'; IntervalDays = 1; RunTime = '02:10'; NextRunTime = [datetime]'2027-01-03 02:10:00' },
                [PSCustomObject]@{ TaskName = 'D'; Profile = 'Work'; VaultId = 'v_2'; State = 'Ready'; IntervalDays = 1; RunTime = '02:15'; NextRunTime = [datetime]'2027-01-03 02:15:00' },
                [PSCustomObject]@{ TaskName = 'E'; Profile = 'Work'; VaultId = 'primary'; State = 'Disabled'; IntervalDays = 1; RunTime = '02:00'; NextRunTime = [datetime]'2027-01-03 02:00:00' },
                [PSCustomObject]@{ TaskName = 'Far'; Profile = 'Work'; VaultId = 'primary'; State = 'Ready'; IntervalDays = 1; RunTime = '04:00'; NextRunTime = [datetime]'2027-01-03 04:00:00' }
            )

            $warnings = @(Get-ScheduleOverlapWarnings -Schedules $schedules -ReferenceTime $ref -HorizonDays 2 -OverlapWindowMinutes 30)
            $text = $warnings -join "`n"
            Assert-True ($warnings.Count -ge 3)
            Assert-True (@($warnings | Where-Object { $_ -match "Conflict: '(A|B)' and '(A|B)' are both scheduled for 2027-01-03 02:00 on the same vault\." -and $_ -match "'A'" -and $_ -match "'B'" }).Count -eq 1)
            Assert-True (@($warnings | Where-Object { $_ -match "Overlap: 'A' \(02:00\) and 'C' \(02:10\)|Overlap: 'C' \(02:10\) and 'A' \(02:00\)" -and $_ -match 'target the same vault within 30 minutes' }).Count -eq 1)
            Assert-True (@($warnings | Where-Object { $_ -match "Overlap: 'B' \(02:00\) and 'C' \(02:10\)|Overlap: 'C' \(02:10\) and 'B' \(02:00\)" -and $_ -match 'target the same vault within 30 minutes' }).Count -eq 1)
            Assert-True (@($warnings | Where-Object { $_ -match 'Overlap:' -and $_ -match "'A'" -and $_ -match "'D'" -and $_ -match 'run within 30 minutes' }).Count -ge 1)
            Assert-False ($text -match "'E'")
            Assert-False ($text -match "'Far'")
        }

        It 'returns no warnings for non-overlapping, disabled or invalid schedules' {
            $ref = [datetime]'2027-01-03 00:00:00'
            $schedules = @(
                [PSCustomObject]@{ TaskName = 'A'; Profile = 'Work'; VaultId = 'primary'; State = 'Ready'; IntervalDays = 1; RunTime = '02:00'; NextRunTime = [datetime]'2027-01-03 01:00:00' },
                [PSCustomObject]@{ TaskName = 'B'; Profile = 'Work'; VaultId = 'primary'; State = 'Ready'; IntervalDays = 1; RunTime = '03:30'; NextRunTime = [datetime]'2027-01-03 03:30:00' },
                [PSCustomObject]@{ TaskName = 'C'; Profile = 'Work'; VaultId = 'primary'; State = 'Disabled'; IntervalDays = 1; RunTime = '01:00'; NextRunTime = [datetime]'2027-01-03 01:00:00' },
                [PSCustomObject]@{ TaskName = 'D'; Profile = 'Work'; VaultId = 'primary'; State = 'Ready'; IntervalDays = 1; RunTime = 'not-a-time'; NextRunTime = $null }
            )
            Assert-Equal 0 @(Get-ScheduleOverlapWarnings -Schedules $schedules -ReferenceTime $ref -HorizonDays 1).Count
        }

        It 'uses StartDate anchoring when NextRunTime is missing or stale' {
            $ref = [datetime]'2027-01-03 00:00:00'
            $schedules = @(
                [PSCustomObject]@{ TaskName = 'Started'; Profile = 'Work'; VaultId = 'primary'; State = 'Ready'; IntervalDays = 2; RunTime = '05:00'; NextRunTime = $null; StartDate = [datetime]'2027-01-01 05:00:00' },
                [PSCustomObject]@{ TaskName = 'Other'; Profile = 'Work'; VaultId = 'v_2'; State = 'Ready'; IntervalDays = 2; RunTime = '05:00'; NextRunTime = $null; StartDate = [datetime]'2027-01-01 05:00:00' }
            )
            $warnings = @(Get-ScheduleOverlapWarnings -Schedules $schedules -ReferenceTime $ref -HorizonDays 3)
            Assert-True ($warnings.Count -ge 1)
            Assert-True (@($warnings | Where-Object { $_ -match "Overlap: 'Started' and 'Other'|Overlap: 'Other' and 'Started'" -and $_ -match 'run within 30 minutes' }).Count -ge 1)
        }
    }

    Context 'Missed-backup reporting' {
        It 'detects missed runs from MissedRuns, stale LastRunTime and stale LastSuccessfulBackup' {
            $now = [datetime]'2027-01-02 12:00:00'
            $tasks = @(
                [PSCustomObject]@{ TaskName = 'MissedCount'; State = 'Ready'; IntervalDays = 1; RunTime = '03:00'; NextRunTime = [datetime]'2027-01-03 03:00:00'; MissedRuns = 1; Profile = 'Work'; VaultId = 'primary' },
                [PSCustomObject]@{ TaskName = 'StaleRun'; State = 'Ready'; IntervalDays = 1; RunTime = '03:00'; NextRunTime = [datetime]'2027-01-03 03:00:00'; LastRunTime = [datetime]'2027-01-01 03:00:00'; Profile = 'Work'; VaultId = 'primary' },
                [PSCustomObject]@{ TaskName = 'FreshRun'; State = 'Ready'; IntervalDays = 1; RunTime = '03:00'; NextRunTime = [datetime]'2027-01-03 03:00:00'; LastRunTime = [datetime]'2027-01-02 03:00:00'; Profile = 'Work'; VaultId = 'primary' },
                [PSCustomObject]@{ TaskName = 'NewTask'; State = 'Ready'; IntervalDays = 1; RunTime = '03:00'; NextRunTime = [datetime]'2027-01-03 03:00:00'; LastRunTime = [datetime]'2026-12-31 03:00:00'; CreatedAt = [datetime]'2027-01-02 05:00:00'; Profile = 'Work'; VaultId = 'primary' },
                [PSCustomObject]@{ TaskName = 'NoSuccess'; State = 'Ready'; IntervalDays = 1; RunTime = '03:00'; NextRunTime = [datetime]'2027-01-03 03:00:00'; Profile = 'Work'; VaultId = 'v_2' },
                [PSCustomObject]@{ TaskName = 'DisabledTask'; State = 'Disabled'; IntervalDays = 1; RunTime = '03:00'; MissedRuns = 4 }
            )

            $report = Get-MissedBackupReport -Tasks $tasks -Now $now -LastSuccessfulBackup ([datetime]'2027-01-01 03:00:00')

            Assert-True $report.AnyMissed
            Assert-Equal 5 @($report.Results).Count
            Assert-Equal 3 $report.MissedCount
            Assert-False (@($report.Results | Where-Object { $_.TaskName -eq 'DisabledTask' }).Count -gt 0)
            $byName = @{}
            foreach ($r in $report.Results) { $byName[$r.TaskName] = $r }
            Assert-True $byName['MissedCount'].Missed
            Assert-Match $byName['MissedCount'].Reason 'Task Scheduler reports 1 missed run\(s\)'
            Assert-True $byName['StaleRun'].Missed
            Assert-Match $byName['StaleRun'].Reason 'Scheduled run at 2027-01-02 03:00 was missed; last run was 2027-01-01 03:00'
            Assert-False $byName['FreshRun'].Missed
            Assert-False $byName['NewTask'].Missed
            Assert-True $byName['NoSuccess'].Missed
            Assert-Match $byName['NoSuccess'].Reason 'No successful backup since scheduled run at 2027-01-02 03:00'
            Assert-False ($byName['MissedCount'].ExpectedRun -eq '')
            Assert-Equal 'Work' $byName['NoSuccess'].Profile
            Assert-Equal 'v_2' $byName['NoSuccess'].VaultId
            Assert-True $byName['NoSuccess'].CatchUpRecommended
            Assert-Equal '3 missed backup schedule(s) detected.' $report.Summary
            Assert-Equal 3 @($report.Missed).Count
        }

        It 'applies the grace period and reports a clean summary' {
            $now = [datetime]'2027-01-02 12:00:00'
            $task = [PSCustomObject]@{
                TaskName = 'Recent'; State = 'Ready'; IntervalDays = 1; RunTime = '11:50'
                NextRunTime = [datetime]'2027-01-02 11:50:00'; LastRunTime = [datetime]'2027-01-01 11:50:00'
            }

            $within = Get-MissedBackupReport -Tasks @($task) -Now $now -GraceMinutes 15
            Assert-False $within.AnyMissed
            Assert-Equal 0 $within.MissedCount
            Assert-Equal 'No missed backups detected.' $within.Summary
            Assert-False $within.Results[0].Missed

            $expired = Get-MissedBackupReport -Tasks @($task) -Now $now -GraceMinutes 5
            Assert-True $expired.AnyMissed
            Assert-Equal 1 $expired.MissedCount
            Assert-True $expired.Results[0].Missed
        }
    }

    Context 'Missed-backup catch-up' {
        It 'triggers once per expected run, deduplicates state and honours WhatIf/disabled' {
            $now = [datetime]'2027-01-02 12:00:00'
            $task = [PSCustomObject]@{
                TaskName = 'SecureVaultAutoBackup_1'; State = 'Ready'; IntervalDays = 1
                RunTime = '03:00'; NextRunTime = [datetime]'2027-01-03 03:00:00'; MissedRuns = 1
            }
            $statePath = Join-Path (New-TestTempDir 'catchup') 'schedule_catchup.json'
            $global:TestTriggered = New-Object System.Collections.Generic.List[string]
            $trigger = { param($TaskName) $global:TestTriggered.Add([string]$TaskName) }
            Set-SecureVaultTestStub -Name 'Get-BackupHistory' -Body { return @() }

            $first = Invoke-MissedBackupCatchUp -Tasks @($task) -Now $now -StatePath $statePath -CatchUpEnabled $true -TriggerAction $trigger
            Assert-Equal 1 $first.TriggeredCount
            Assert-Equal 1 $first.Actions.Count
            Assert-True $first.Actions[0].Triggered
            Assert-Equal 'SecureVaultAutoBackup_1' $global:TestTriggered[0]
            Assert-True (Test-Path -LiteralPath $statePath)
            $saved = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
            $savedExpected = $saved.SecureVaultAutoBackup_1
            if ($savedExpected -is [datetime]) { $savedExpected = $savedExpected.ToString('o') }
            Assert-Equal ([string]$first.Report.Missed[0].ExpectedRun) ([string]$savedExpected)

            $second = Invoke-MissedBackupCatchUp -Tasks @($task) -Now $now -StatePath $statePath -CatchUpEnabled $true -TriggerAction $trigger
            Assert-Equal 0 $second.TriggeredCount
            Assert-True $second.Actions[0].Skipped
            Assert-Match $second.Actions[0].Message 'already triggered'
            Assert-Equal 1 $global:TestTriggered.Count

            $whatIfState = Join-Path (New-TestTempDir 'catchup') 'whatif.json'
            $whatIf = Invoke-MissedBackupCatchUp -Tasks @($task) -Now $now -StatePath $whatIfState -CatchUpEnabled $true -TriggerAction $trigger -WhatIf
            Assert-Equal 0 $whatIf.TriggeredCount
            Assert-True $whatIf.Actions[0].Skipped
            Assert-Match $whatIf.Actions[0].Message 'WhatIf: would trigger'
            Assert-Equal 1 $global:TestTriggered.Count

            $disabledState = Join-Path (New-TestTempDir 'catchup') 'disabled.json'
            $disabled = Invoke-MissedBackupCatchUp -Tasks @($task) -Now $now -StatePath $disabledState -CatchUpEnabled $false -TriggerAction $trigger
            Assert-Equal 0 $disabled.TriggeredCount
            Assert-True $disabled.Actions[0].Skipped
            Assert-Match $disabled.Actions[0].Message 'Catch-up disabled'
            Assert-Equal 1 $global:TestTriggered.Count
        }

        It 'records trigger failures without marking the run as triggered' {
            $now = [datetime]'2027-01-02 12:00:00'
            $task = [PSCustomObject]@{
                TaskName = 'TaskFail'; State = 'Ready'; IntervalDays = 1
                RunTime = '03:00'; NextRunTime = [datetime]'2027-01-03 03:00:00'; MissedRuns = 1
            }
            $statePath = Join-Path (New-TestTempDir 'catchup') 'state.json'
            Set-SecureVaultTestStub -Name 'Get-BackupHistory' -Body { return @() }
            $trigger = { param($TaskName) throw 'task scheduler busy' }

            $result = Invoke-MissedBackupCatchUp -Tasks @($task) -Now $now -StatePath $statePath -CatchUpEnabled $true -TriggerAction $trigger
            Assert-Equal 0 $result.TriggeredCount
            Assert-False $result.Actions[0].Triggered
            Assert-Match $result.Actions[0].Message 'Catch-up trigger failed'
            Assert-Match $result.Actions[0].Message 'task scheduler busy'
        }
    }

    Context 'Task metadata and condition settings' {
        It 'Get-BackupTaskMeta parses profile/vault descriptions and resolves current names' {
            $vaults = @(
                [PSCustomObject]@{ Id = 'primary'; Name = 'Main' },
                [PSCustomObject]@{ Id = 'v_2'; Name = 'Archive' }
            )
            Set-SecureVaultTestState @{ CurrentProfile = 'Work'; ProfileVaults = $vaults; SelectedVaultId = 'primary'; SelectedVaultName = 'Main' }

            $explicit = Get-BackupTaskMeta -Task ([PSCustomObject]@{ Description = 'SecureVault profile: Work | vault: Archive | id: v_2' })
            Assert-Equal 'Work' $explicit.Profile
            Assert-Equal 'Archive' $explicit.VaultName
            Assert-Equal 'v_2' $explicit.VaultId
            Assert-True $explicit.HasExplicitVault

            $other = Get-BackupTaskMeta -Task ([PSCustomObject]@{ Description = 'SecureVault profile: Other | vault: Family | id: v_9' })
            Assert-Equal 'Other' $other.Profile
            Assert-Equal 'Family' $other.VaultName
            Assert-Equal 'v_9' $other.VaultId
            Assert-True $other.HasExplicitVault

            $legacy = Get-BackupTaskMeta -Task ([PSCustomObject]@{ Description = 'SecureVault profile: Work' })
            Assert-Equal 'Work' $legacy.Profile
            Assert-Equal 'Main' $legacy.VaultName
            Assert-Equal 'primary' $legacy.VaultId
            Assert-False $legacy.HasExplicitVault

            $currentMissing = Get-BackupTaskMeta -Task ([PSCustomObject]@{ Description = 'SecureVault profile: Work | vault: Ghost | id: v_missing' })
            Assert-Equal 'Unknown vault' $currentMissing.VaultName
            Assert-True $currentMissing.HasExplicitVault

            $noDesc = Get-BackupTaskMeta -Task ([PSCustomObject]@{ Description = '' })
            Assert-Equal 'Default' $noDesc.Profile
            Assert-Equal 'Main Vault' $noDesc.VaultName
            Assert-Equal 'primary' $noDesc.VaultId

            Set-SecureVaultTestState @{ CurrentProfile = 'Work'; ProfileVaults = @([PSCustomObject]@{ Id = 'v_1'; Name = 'OnlyVault' }) }
            $single = Get-BackupTaskMeta -Task ([PSCustomObject]@{ Description = 'SecureVault profile: Work' })
            Assert-Equal 'OnlyVault' $single.VaultName
        }

        It 'New-ScheduledTaskConditionSettings maps catch-up, AC and network options' {
            Set-SecureVaultTestStub -Name 'New-ScheduledTaskSettingsSet' -Body {
                [CmdletBinding()]
                param(
                    $ExecutionTimeLimit,
                    $MultipleInstances,
                    [switch]$StartWhenAvailable,
                    [switch]$AllowStartIfOnBatteries,
                    [switch]$DontStopIfGoingOnBatteries,
                    [switch]$RunOnlyIfNetworkAvailable
                )
                $bound = @{}
                foreach ($k in $PSBoundParameters.Keys) { $bound[$k] = $PSBoundParameters[$k] }
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'New-ScheduledTaskSettingsSet'; Args = $bound })
                return [PSCustomObject]@{ Bound = $bound }
            }

            $default = New-ScheduledTaskConditionSettings
            Assert-Equal 'IgnoreNew' $default.Bound['MultipleInstances']
            Assert-Equal 2 $default.Bound['ExecutionTimeLimit'].TotalHours
            Assert-True $default.Bound.ContainsKey('StartWhenAvailable')
            Assert-True $default.Bound.ContainsKey('AllowStartIfOnBatteries')
            Assert-True $default.Bound.ContainsKey('DontStopIfGoingOnBatteries')
            Assert-False $default.Bound.ContainsKey('RunOnlyIfNetworkAvailable')

            $acNet = New-ScheduledTaskConditionSettings -CatchUp $false -ACOnly $true -RequireNetwork $true
            Assert-False $acNet.Bound.ContainsKey('StartWhenAvailable')
            Assert-False $acNet.Bound.ContainsKey('AllowStartIfOnBatteries')
            Assert-False $acNet.Bound.ContainsKey('DontStopIfGoingOnBatteries')
            Assert-True $acNet.Bound.ContainsKey('RunOnlyIfNetworkAvailable')

            Assert-Equal 2 (Get-TestCalls 'New-ScheduledTaskSettingsSet').Count
        }
    }

    Context 'Schedule registration, update, removal and status' {
        It 'Register-BackupTask computes the next suffix and pins a non-primary vault' {
            Set-SecureVaultTestState @{
                CurrentProfile    = 'Work'
                ProfileVaults     = @(
                    [PSCustomObject]@{ Id = 'primary'; Name = 'Main' },
                    [PSCustomObject]@{ Id = 'v_2'; Name = 'Archive' }
                )
                SelectedVaultId   = 'v_2'
                SelectedVaultName = 'Archive'
            }
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $false }
            Set-SecureVaultTestStub -Name 'Get-AllBackupTasks' -Body {
                return @(
                    [PSCustomObject]@{ TaskName = 'SecureVaultAutoBackup_1' },
                    [PSCustomObject]@{ TaskName = 'SecureVaultAutoBackup_3' },
                    [PSCustomObject]@{ TaskName = 'OtherTask_9' }
                )
            }
            Set-SecureVaultTestStub -Name 'New-ScheduledTaskAction' -Body {
                [CmdletBinding()]
                param([string]$Execute, [string]$Argument)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'New-ScheduledTaskAction'; Args = @{ Execute = $Execute; Argument = $Argument } })
                return [PSCustomObject]@{ Execute = $Execute; Argument = $Argument }
            }
            Set-SecureVaultTestStub -Name 'New-ScheduledTaskTrigger' -Body {
                [CmdletBinding()]
                param([switch]$Daily, [int]$DaysInterval, [string]$At)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'New-ScheduledTaskTrigger'; Args = @{ Daily = $Daily; DaysInterval = $DaysInterval; At = $At } })
                return [PSCustomObject]@{ DaysInterval = $DaysInterval; At = $At }
            }
            Set-SecureVaultTestStub -Name 'New-ScheduledTaskPrincipal' -Body {
                [CmdletBinding()]
                param([string]$UserId, [string]$LogonType, [string]$RunLevel)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'New-ScheduledTaskPrincipal'; Args = @{ UserId = $UserId; LogonType = $LogonType; RunLevel = $RunLevel } })
                return [PSCustomObject]@{ UserId = $UserId }
            }
            Set-SecureVaultTestStub -Name 'New-ScheduledTaskConditionSettings' -Body {
                param([bool]$CatchUp, [bool]$ACOnly, [bool]$RequireNetwork)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'New-ScheduledTaskConditionSettings'; Args = @{ CatchUp = $CatchUp; ACOnly = $ACOnly; RequireNetwork = $RequireNetwork } })
                return [PSCustomObject]@{ Tag = 'settings' }
            }
            Set-SecureVaultTestStub -Name 'Register-ScheduledTask' -Body {
                [CmdletBinding()]
                param([string]$TaskName, $Action, $Trigger, $Settings, [string]$Description, $Principal)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Register-ScheduledTask'; Args = @{ TaskName = $TaskName; Action = $Action; Trigger = $Trigger; Settings = $Settings; Description = $Description; Principal = $Principal } })
                return [PSCustomObject]@{ TaskName = $TaskName }
            }

            Assert-NoThrow { Register-BackupTask -IntervalDays 7 -RunTime '03:30' -CatchUp $true -ACOnly $true -RequireNetwork $true }

            $action = Get-TestCalls 'New-ScheduledTaskAction'
            Assert-Equal 1 $action.Count
            Assert-Equal 'powershell.exe' $action[0].Args.Execute
            Assert-Match $action[0].Args.Argument '-AutoBackup'
            Assert-Match $action[0].Args.Argument '-ProfileName "Work"'
            Assert-Match $action[0].Args.Argument '-VaultName "Archive"'
            Assert-Match $action[0].Args.Argument '-VaultId "v_2"'
            Assert-Equal 1 (Get-TestCalls 'New-ScheduledTaskTrigger').Count
            Assert-Equal 7 (Get-TestCalls 'New-ScheduledTaskTrigger')[0].Args.DaysInterval
            Assert-Equal '03:30' (Get-TestCalls 'New-ScheduledTaskTrigger')[0].Args.At
            $cond = Get-TestCalls 'New-ScheduledTaskConditionSettings'
            Assert-Equal $true $cond[0].Args.CatchUp
            Assert-Equal $true $cond[0].Args.ACOnly
            Assert-Equal $true $cond[0].Args.RequireNetwork
            $register = Get-TestCalls 'Register-ScheduledTask'
            Assert-Equal 1 $register.Count
            Assert-Equal 'SecureVaultAutoBackup_4' $register[0].Args.TaskName
            Assert-Equal 'SecureVault profile: Work | vault: Archive | id: v_2' $register[0].Args.Description
            Assert-Equal 'settings' $register[0].Args.Settings.Tag
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match "Schedule 'SecureVaultAutoBackup_4' created" }).Count -gt 0)
        }

        It 'Register-BackupTask keeps the legacy single-vault identity for the primary vault' {
            Set-SecureVaultTestState @{
                CurrentProfile    = 'Default'
                ProfileVaults     = @([PSCustomObject]@{ Id = 'primary'; Name = 'Main' })
                SelectedVaultId   = 'primary'
                SelectedVaultName = 'Main'
            }
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $false }
            Set-SecureVaultTestStub -Name 'Get-AllBackupTasks' -Body { return @() }
            Set-SecureVaultTestStub -Name 'New-ScheduledTaskAction' -Body {
                [CmdletBinding()]
                param([string]$Execute, [string]$Argument)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'New-ScheduledTaskAction'; Args = @{ Execute = $Execute; Argument = $Argument } })
                return [PSCustomObject]@{ Argument = $Argument }
            }
            Set-SecureVaultTestStub -Name 'New-ScheduledTaskTrigger' -Body { [CmdletBinding()] param([switch]$Daily, [int]$DaysInterval, [string]$At) return [PSCustomObject]@{ At = $At } }
            Set-SecureVaultTestStub -Name 'New-ScheduledTaskPrincipal' -Body { [CmdletBinding()] param([string]$UserId, [string]$LogonType, [string]$RunLevel) return [PSCustomObject]@{ UserId = $UserId } }
            Set-SecureVaultTestStub -Name 'New-ScheduledTaskConditionSettings' -Body { param([bool]$CatchUp, [bool]$ACOnly, [bool]$RequireNetwork) return [PSCustomObject]@{ Tag = 'settings' } }
            Set-SecureVaultTestStub -Name 'Register-ScheduledTask' -Body {
                [CmdletBinding()]
                param([string]$TaskName, $Action, $Trigger, $Settings, [string]$Description, $Principal)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Register-ScheduledTask'; Args = @{ TaskName = $TaskName; Description = $Description } })
                return [PSCustomObject]@{ TaskName = $TaskName }
            }

            Assert-NoThrow { Register-BackupTask -IntervalDays 1 -RunTime '23:00' }

            $arg = (Get-TestCalls 'New-ScheduledTaskAction')[0].Args.Argument
            Assert-Match $arg '-ProfileName "Default"'
            Assert-False ($arg -match '-VaultName')
            Assert-False ($arg -match '-VaultId')
            $reg = Get-TestCalls 'Register-ScheduledTask'
            Assert-Equal 'SecureVaultAutoBackup_1' $reg[0].Args.TaskName
            Assert-Equal 'SecureVault profile: Default' $reg[0].Args.Description
        }

        It 'Register-BackupTask routes through the helper and surfaces helper errors' {
            Set-SecureVaultTestState @{
                CurrentProfile    = 'Work'
                ProfileVaults     = @(
                    [PSCustomObject]@{ Id = 'primary'; Name = 'Main' },
                    [PSCustomObject]@{ Id = 'v_2'; Name = 'Archive' }
                )
                SelectedVaultId   = 'v_2'
                SelectedVaultName = 'Archive'
            }
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $true }
            Set-SecureVaultTestStub -Name 'Get-AllBackupTasks' -Body { return @([PSCustomObject]@{ TaskName = 'SecureVaultAutoBackup_2' }) }
            Set-SecureVaultTestStub -Name 'Invoke-PrivilegedHelper' -Body {
                param([string]$Operation, $Arguments)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-PrivilegedHelper'; Args = @{ Operation = $Operation; Arguments = $Arguments } })
                if ($global:TestHelperOk) {
                    return [PSCustomObject]@{ Success = $true; Data = @{}; Error = '' }
                }
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = 'helper denied schedule' }
            }

            $global:TestHelperOk = $true
            Assert-NoThrow { Register-BackupTask -IntervalDays 5 -RunTime '01:15' -CatchUp $false -ACOnly $true -RequireNetwork $false }
            $calls = Get-TestCalls 'Invoke-PrivilegedHelper'
            Assert-Equal 'ScheduleRegister' $calls[0].Args.Operation
            $a = $calls[0].Args.Arguments
            Assert-Equal 'SecureVaultAutoBackup_3' $a.TaskName
            Assert-Equal 'Work' $a.ProfileName
            Assert-Equal 'Archive' $a.VaultName
            Assert-Equal 'v_2' $a.VaultId
            Assert-Equal $true $a.IncludeVault
            Assert-Equal 5 $a.IntervalDays
            Assert-Equal '01:15' $a.RunTime
            Assert-Equal 'SecureVault profile: Work | vault: Archive | id: v_2' $a.Description
            Assert-Equal $false $a.CatchUp
            Assert-Equal $true $a.ACOnly
            Assert-Equal $false $a.RequireNetwork
            Assert-Equal 0 (Get-TestCalls 'New-ScheduledTaskAction').Count

            $global:TestHelperOk = $false
            Assert-Throws { Register-BackupTask -IntervalDays 1 -RunTime '01:15' } -Pattern 'helper denied schedule'
        }

        It 'Update-BackupTaskConditions updates locally or through the helper' {
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $false }
            Set-SecureVaultTestStub -Name 'New-ScheduledTaskConditionSettings' -Body {
                param([bool]$CatchUp, [bool]$ACOnly, [bool]$RequireNetwork)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'New-ScheduledTaskConditionSettings'; Args = @{ CatchUp = $CatchUp; ACOnly = $ACOnly; RequireNetwork = $RequireNetwork } })
                return [PSCustomObject]@{ Tag = 'settings' }
            }
            Set-SecureVaultTestStub -Name 'Set-ScheduledTask' -Body {
                [CmdletBinding()]
                param([string]$TaskName, $Settings)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Set-ScheduledTask'; Args = @{ TaskName = $TaskName; Settings = $Settings } })
            }

            Assert-NoThrow { Update-BackupTaskConditions -TaskName 'SecureVaultAutoBackup_1' -CatchUp $false -ACOnly $true -RequireNetwork $true }
            $set = Get-TestCalls 'Set-ScheduledTask'
            Assert-Equal 1 $set.Count
            Assert-Equal 'SecureVaultAutoBackup_1' $set[0].Args.TaskName
            Assert-Equal 'settings' $set[0].Args.Settings.Tag
            $cond = Get-TestCalls 'New-ScheduledTaskConditionSettings'
            Assert-Equal $false $cond[0].Args.CatchUp
            Assert-Equal $true $cond[0].Args.ACOnly
            Assert-Equal $true $cond[0].Args.RequireNetwork

            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $true }
            Set-SecureVaultTestStub -Name 'Invoke-PrivilegedHelper' -Body {
                param([string]$Operation, $Arguments)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-PrivilegedHelper'; Args = @{ Operation = $Operation; Arguments = $Arguments } })
                if ($global:TestUpdateOk) { return [PSCustomObject]@{ Success = $true; Data = @{}; Error = '' } }
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = 'update failed' }
            }
            $global:TestUpdateOk = $true
            Assert-NoThrow { Update-BackupTaskConditions -TaskName 'SecureVaultAutoBackup_1' -CatchUp $true -ACOnly $false -RequireNetwork $false }
            $helper = Get-TestCalls 'Invoke-PrivilegedHelper'
            Assert-Equal 'ScheduleRegister' $helper[0].Args.Operation
            Assert-Equal $true $helper[0].Args.Arguments.UpdateExisting
            Assert-Equal 'SecureVaultAutoBackup_1' $helper[0].Args.Arguments.TaskName
            Assert-Equal $true $helper[0].Args.Arguments.CatchUp

            $global:TestUpdateOk = $false
            Assert-Throws { Update-BackupTaskConditions -TaskName 'SecureVaultAutoBackup_1' } -Pattern 'update failed'
        }

        It 'Remove-BackupTask handles local success, local failure and helper results' {
            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $false }
            Set-SecureVaultTestStub -Name 'Unregister-ScheduledTask' -Body {
                [CmdletBinding()]
                param([string]$TaskName, [switch]$Confirm)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Unregister-ScheduledTask'; Args = @{ TaskName = $TaskName; Confirm = $Confirm } })
                if ($global:TestRemoveThrow) { throw 'task busy' }
            }

            $global:TestRemoveThrow = $false
            Assert-NoThrow { Remove-BackupTask -TaskName 'SecureVaultAutoBackup_1' }
            $calls = Get-TestCalls 'Unregister-ScheduledTask'
            Assert-Equal 1 $calls.Count
            Assert-Equal 'SecureVaultAutoBackup_1' $calls[0].Args.TaskName
            Assert-False $calls[0].Args.Confirm
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match "Scheduled task 'SecureVaultAutoBackup_1' removed" }).Count -gt 0)

            $global:TestRemoveThrow = $true
            Assert-NoThrow { Remove-BackupTask -TaskName 'SecureVaultAutoBackup_2' }
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'Remove task: task busy' }).Count -gt 0)

            Set-SecureVaultTestStub -Name 'Test-UsePrivilegeHelper' -Body { return $true }
            Set-SecureVaultTestStub -Name 'Invoke-PrivilegedHelper' -Body {
                param([string]$Operation, $Arguments)
                [void]$global:SecureVaultTestCalls.Add([PSCustomObject]@{ Name = 'Invoke-PrivilegedHelper'; Args = @{ Operation = $Operation; Arguments = $Arguments } })
                if ($global:TestHelperRemoveOk) { return [PSCustomObject]@{ Success = $true; Data = @{}; Error = '' } }
                return [PSCustomObject]@{ Success = $false; Data = $null; Error = 'remove denied' }
            }
            $global:TestHelperRemoveOk = $true
            Assert-NoThrow { Remove-BackupTask -TaskName 'SecureVaultAutoBackup_3' }
            $helper = Get-TestCalls 'Invoke-PrivilegedHelper'
            Assert-Equal 'ScheduleUnregister' $helper[0].Args.Operation
            Assert-Equal 'SecureVaultAutoBackup_3' $helper[0].Args.Arguments.TaskName

            $global:TestHelperRemoveOk = $false
            Assert-NoThrow { Remove-BackupTask -TaskName 'SecureVaultAutoBackup_4' }
            Assert-True (@(Get-TestLogLines | Where-Object { $_ -match 'Remove task: remove denied' }).Count -gt 0)
        }

        It 'Get-BackupTaskStatus formats tasks and handles empty or error states' {
            Set-SecureVaultTestStub -Name 'Get-AllBackupTasks' -Body { return @() }
            Assert-Equal 'No schedules configured' (Get-BackupTaskStatus)

            Set-SecureVaultTestStub -Name 'Get-AllBackupTasks' -Body {
                return @(
                    [PSCustomObject]@{ TaskName = 'SecureVaultAutoBackup_1'; State = 'Ready' },
                    [PSCustomObject]@{ TaskName = 'SecureVaultAutoBackup_2'; State = 'Disabled' }
                )
            }
            Set-SecureVaultTestStub -Name 'Get-ScheduledTaskInfo' -Body {
                [CmdletBinding()]
                param([string]$TaskName)
                if ($TaskName -eq 'SecureVaultAutoBackup_1') {
                    return [PSCustomObject]@{ NextRunTime = [datetime]'2027-01-04 03:00:00' }
                }
                return [PSCustomObject]@{ NextRunTime = [datetime]::MinValue }
            }
            $status = Get-BackupTaskStatus
            Assert-Match $status 'SecureVaultAutoBackup_1: next=01/04 03:00 state=Ready'
            Assert-Match $status ('SecureVaultAutoBackup_2: next=' + [char]0x2014 + ' state=Disabled')

            Set-SecureVaultTestStub -Name 'Get-AllBackupTasks' -Body { throw 'task service unavailable' }
            Assert-Equal 'Status unknown' (Get-BackupTaskStatus)
        }
    }
}

#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [string]$OperatorIP='100.91.27.70',
    [switch]$Revoke
)
$ErrorActionPreference='Stop'
$username='vmdeploy001'
$port=22222
$task='CustomerVM-Deployment-SSH'
$rule='CustomerVM-Deployment-SSH-In'
$root=Join-Path $env:ProgramData 'CustomerVM-Deployment-SSH'
$marker=Join-Path $root 'account-sid.txt'
$sshd=Join-Path $env:WINDIR 'System32\OpenSSH\sshd.exe'
$keygen=Join-Path $env:WINDIR 'System32\OpenSSH\ssh-keygen.exe'

if($Revoke){
    if(!(Test-Path -LiteralPath $marker)){throw 'No account created by this package was found.'}
    $account=Get-LocalUser -Name $username -ErrorAction SilentlyContinue
    $expectedSid=(Get-Content -LiteralPath $marker -Raw).Trim()
    if($account -and $account.SID.Value -ne $expectedSid){throw 'Account SID changed. Inspect manually before revoking.'}
    if($account){Disable-LocalUser -SID $account.SID}
    if(Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue){Disable-NetFirewallRule -Name $rule}
    if(Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue){
        Stop-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
        Disable-ScheduledTask -TaskName $task|Out-Null
    }
    Write-Output 'Temporary SSH access revoked.'
    return
}

$source=[Net.IPAddress]::Parse($OperatorIP).GetAddressBytes()
if($source.Length -ne 4 -or $source[0] -ne 100 -or $source[1] -lt 64 -or $source[1] -gt 127){throw 'OperatorIP must be the operator Tailscale IPv4 address.'}
$ts=Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
if(!(Test-Path -LiteralPath $ts)){throw 'Install and sign in to Tailscale first.'}
$address=(& $ts ip -4|Select-Object -First 1)
if($LASTEXITCODE -or !$address){throw 'The host does not have a Tailscale IPv4 address.'}
$address=$address.Trim()
if(!(Get-NetIPAddress -IPAddress $address -AddressFamily IPv4 -ErrorAction SilentlyContinue)){throw 'The Tailscale address is not assigned to this host.'}
$publicKey=(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'deployment.pub') -Raw).Trim()
if($publicKey -notmatch '^ssh-ed25519 [A-Za-z0-9+/=]+(?: [^\r\n]+)?$'){throw 'Invalid public key file.'}
if((Test-Path -LiteralPath $root) -or (Get-LocalUser -Name $username -ErrorAction SilentlyContinue) -or (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue) -or (Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue) -or (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)){throw 'A deployment SSH resource already exists. Inspect the previous setup before repeating.'}

if(!(Test-Path -LiteralPath $sshd)){
    $feature=Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0'
    if($feature.RestartNeeded){throw 'Windows requests a restart to finish OpenSSH installation. Run this script again afterwards.'}
}
if(!(Test-Path -LiteralPath $sshd) -or !(Test-Path -LiteralPath $keygen)){throw 'OpenSSH Server and keygen could not be found.'}

New-Item -ItemType Directory -Path $root|Out-Null
& icacls.exe $root /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
if($LASTEXITCODE){throw 'Could not protect the deployment SSH directory.'}
$hostKey=Join-Path $root 'ssh_host_ed25519_key'
$p=Start-Process -FilePath $keygen -ArgumentList ('-q -t ed25519 -N "" -f "'+$hostKey+'"') -WindowStyle Hidden -Wait -PassThru
if($p.ExitCode -ne 0){throw 'Could not generate the dedicated SSH host key.'}
& icacls.exe $hostKey /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F'|Out-Null
if($LASTEXITCODE){throw 'Could not protect the SSH host key.'}

$authorized=Join-Path $root 'authorized_keys'
[IO.File]::WriteAllText($authorized,$publicKey+[Environment]::NewLine,[Text.UTF8Encoding]::new($false))
& icacls.exe $authorized /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F'|Out-Null
if($LASTEXITCODE){throw 'Could not protect authorized_keys.'}
$config=Join-Path $root 'sshd_config'
$rootForSsh=$root.Replace('\','/')
$lines=@(
    "Port $port"
    "ListenAddress $address"
    ('HostKey "'+$rootForSsh+'/ssh_host_ed25519_key"')
    ('AuthorizedKeysFile "'+$rootForSsh+'/authorized_keys"')
    "AllowUsers $username@$OperatorIP"
    'AuthenticationMethods publickey'
    'PubkeyAuthentication yes'
    'PasswordAuthentication no'
    'AllowTcpForwarding no'
    'AllowAgentForwarding no'
    'PermitTunnel no'
    'Subsystem sftp internal-sftp'
)
[IO.File]::WriteAllLines($config,$lines,[Text.UTF8Encoding]::new($false))
& $sshd -t -f $config
if($LASTEXITCODE){throw 'The dedicated sshd configuration did not validate.'}

$rng=[Security.Cryptography.RandomNumberGenerator]::Create()
try{$random=New-Object byte[] 24;$rng.GetBytes($random)}finally{$rng.Dispose()}
$password=ConvertTo-SecureString ('Aa9!'+[Convert]::ToBase64String($random)) -AsPlainText -Force
$account=New-LocalUser -Name $username -Password $password -AccountExpires (Get-Date).AddDays(1) -Description 'Temporary Hyper-V deployment'
$account.SID.Value|Set-Content -LiteralPath $marker -Encoding ASCII
Add-LocalGroupMember -SID 'S-1-5-32-544' -Member $account
New-NetFirewallRule -Name $rule -DisplayName 'Temporary customer VM deployment SSH' -Direction Inbound -Action Allow -Profile Any -Program $sshd -Protocol TCP -LocalPort $port -LocalAddress $address -RemoteAddress $OperatorIP | Out-Null
$action=New-ScheduledTaskAction -Execute $sshd -Argument ('-D -f "'+$config+'"') -WorkingDirectory $root
$trigger=New-ScheduledTaskTrigger -AtStartup
$settings=New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit ([timespan]::Zero) -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName $task -Action $action -Trigger $trigger -Settings $settings -User SYSTEM -RunLevel Highest|Out-Null
Start-ScheduledTask -TaskName $task
for($i=0;$i -lt 12;$i++){
    $listener=Get-NetTCPConnection -LocalAddress $address -LocalPort $port -State Listen -ErrorAction SilentlyContinue
    if($listener){break}
    Start-Sleep -Milliseconds 500
}
if(!$listener){throw 'The restricted SSH listener did not start. Check the scheduled task result before retrying.'}
'Send the operator these details through your existing trusted contact channel:'
"SSH target: $username@$address port $port"
& $keygen -lf ($hostKey+'.pub')

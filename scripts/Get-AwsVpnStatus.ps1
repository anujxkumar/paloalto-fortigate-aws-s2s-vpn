<#
.SYNOPSIS
  AWS Site-to-Site VPN tunnel status with AWS Tools for PowerShell.
.EXAMPLE
  Set-AWSCredential -ProfileName ops; Set-DefaultAWSRegion us-east-1
  .\Get-AwsVpnStatus.ps1
#>
Import-Module AWS.Tools.EC2
Get-EC2VpnConnection | ForEach-Object {
    $c = $_
    $c.VgwTelemetry | ForEach-Object {
        [pscustomobject]@{
            Connection = $c.VpnConnectionId
            Outside    = $_.OutsideIpAddress
            Status     = $_.Status
            Routes     = $_.AcceptedRouteCount
            Message    = $_.StatusMessage
            Changed    = $_.LastStatusChange
        }
    }
} | Format-Table -AutoSize

# Helpers to look at and type into a Hyper-V VM console without vmconnect.
# Needs membership in "Hyper-V Administrators" (no elevation).
#   . .\vmctl.ps1
#   Save-VMScreen -VMName esptest -Path shot.png
#   Send-VMKey -VMName esptest -Key 0x0D        # virtual-key code (Enter)
#   Send-VMText -VMName esptest -Text 'hello'

Add-Type -AssemblyName System.Drawing

function Get-VMCim([string]$VMName) {
    Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_ComputerSystem -Filter "ElementName='$VMName'"
}

function Save-VMScreen([string]$VMName, [string]$Path, [int]$Width = 1024, [int]$Height = 768) {
    $vm = Get-VMCim $VMName
    $svc = Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_VirtualSystemManagementService
    $settings = Get-CimAssociatedInstance -InputObject $vm -ResultClassName Msvm_VirtualSystemSettingData |
        Where-Object VirtualSystemType -eq 'Microsoft:Hyper-V:System:Realized'
    $r = Invoke-CimMethod -InputObject $svc -MethodName GetVirtualSystemThumbnailImage -Arguments @{
        TargetSystem = $settings; WidthPixels = [uint16]$Width; HeightPixels = [uint16]$Height }
    if ($r.ReturnValue -ne 0) { throw "GetVirtualSystemThumbnailImage failed: $($r.ReturnValue)" }
    $bytes = [byte[]]$r.ImageData
    $bmp = New-Object System.Drawing.Bitmap($Width, $Height, [System.Drawing.Imaging.PixelFormat]::Format16bppRgb565)
    $rect = New-Object System.Drawing.Rectangle(0, 0, $Width, $Height)
    $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::WriteOnly, $bmp.PixelFormat)
    for ($y = 0; $y -lt $Height; $y++) {
        [System.Runtime.InteropServices.Marshal]::Copy($bytes, $y * $Width * 2, [IntPtr]($data.Scan0.ToInt64() + $y * $data.Stride), $Width * 2)
    }
    $bmp.UnlockBits($data)
    $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
}

function Get-VMKeyboard([string]$VMName) {
    Get-CimAssociatedInstance -InputObject (Get-VMCim $VMName) -ResultClassName Msvm_Keyboard
}

function Send-VMKey([string]$VMName, [int]$Key, [int]$Count = 1) {
    $kb = Get-VMKeyboard $VMName
    for ($i = 0; $i -lt $Count; $i++) {
        Invoke-CimMethod -InputObject $kb -MethodName TypeKey -Arguments @{ keyCode = $Key } | Out-Null
        Start-Sleep -Milliseconds 300
    }
}

function Send-VMText([string]$VMName, [string]$Text) {
    $kb = Get-VMKeyboard $VMName
    Invoke-CimMethod -InputObject $kb -MethodName TypeText -Arguments @{ asciiText = $Text } | Out-Null
}

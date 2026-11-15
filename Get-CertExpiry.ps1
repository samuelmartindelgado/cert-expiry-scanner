<#
.SYNOPSIS
    Avisa de los certificados del equipo local que van a caducar.

.DESCRIPTION
    Revisa en modo solo lectura los almacenes de certificados de la maquina, el
    certificado que usa el Escritorio remoto y los enlaces HTTPS de IIS. No se
    conecta a otros equipos y no modifica nada.

.PARAMETER WarnDays
    Dias de antelacion para marcar un certificado como 'Aviso'. Por defecto 30.

.PARAMETER CriticalDays
    Dias de antelacion para marcar un certificado como 'Critico'. Por defecto 7.

.PARAMETER StoreName
    Almacenes de Cert:\LocalMachine que se revisan. Los que no existen se omiten.

.PARAMETER OutputPath
    Carpeta donde se escriben certs.json, certs.csv y report.html.

.EXAMPLE
    .\Get-CertExpiry.ps1

.EXAMPLE
    .\Get-CertExpiry.ps1 -WarnDays 45 -CriticalDays 10 -OutputPath .\salida

.NOTES
    Codigo de salida: 0 todo OK, 1 algun Aviso, 2 algun Critico o Caducado.
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 3650)]
    [int] $WarnDays = 30,

    [ValidateRange(0, 3650)]
    [int] $CriticalDays = 7,

    [string[]] $StoreName = @('My', 'WebHosting', 'Remote Desktop'),

    [string] $OutputPath
)

$ErrorActionPreference = 'Stop'

$modulePath = Join-Path -Path $PSScriptRoot -ChildPath 'lib/CertExpiry.psm1'
Import-Module -Name $modulePath -Force

$rows = @(Get-CertExpiryReport -WarnDays $WarnDays -CriticalDays $CriticalDays -StoreName $StoreName)

if ($rows.Count -gt 0) {
    $rows |
        Format-Table -AutoSize -Property Almacen, Asunto, Caduca, DiasRestantes, Estado, UsadoPor, TieneClavePrivada |
        Out-Host
}
else {
    Write-Output 'No se han encontrado certificados en los almacenes revisados.'
}

if ($OutputPath) {
    $outputDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
    if (-not (Test-Path -LiteralPath $outputDirectory)) {
        $null = New-Item -ItemType Directory -Path $outputDirectory -Force
    }

    $exportRows = @(
        foreach ($row in $rows) {
            [pscustomobject]@{
                Almacen           = $row.Almacen
                Asunto            = $row.Asunto
                Emisor            = $row.Emisor
                Caduca            = ([datetime]$row.Caduca).ToString('yyyy-MM-dd HH:mm:ss')
                DiasRestantes     = [int]$row.DiasRestantes
                Estado            = $row.Estado
                Huella            = $row.Huella
                UsadoPor          = $row.UsadoPor
                TieneClavePrivada = [bool]$row.TieneClavePrivada
            }
        }
    )

    $jsonPath = Join-Path -Path $outputDirectory -ChildPath 'certs.json'
    if ($exportRows.Count -gt 0) {
        $jsonItems = @($exportRows | ForEach-Object { $_ | ConvertTo-Json -Depth 4 -Compress })
        $json = '[' + ($jsonItems -join ',') + ']'
    }
    else {
        $json = '[]'
    }
    Set-Content -LiteralPath $jsonPath -Value $json -Encoding UTF8

    $csvPath = Join-Path -Path $outputDirectory -ChildPath 'certs.csv'
    if ($exportRows.Count -gt 0) {
        $csvLines = @($exportRows | ConvertTo-Csv -NoTypeInformation)
    }
    else {
        $csvLines = @('"Almacen","Asunto","Emisor","Caduca","DiasRestantes","Estado","Huella","UsadoPor","TieneClavePrivada"')
    }
    Set-Content -LiteralPath $csvPath -Value $csvLines -Encoding UTF8

    $htmlPath = Join-Path -Path $outputDirectory -ChildPath 'report.html'
    ConvertTo-CertHtml -Rows $rows -Path $htmlPath

    Write-Verbose "Resultados guardados en '$outputDirectory'."
}

$expiredCount = @($rows | Where-Object { $_.Estado -eq 'Caducado' }).Count
$criticalCount = @($rows | Where-Object { $_.Estado -eq 'Critico' }).Count
$warningCount = @($rows | Where-Object { $_.Estado -eq 'Aviso' }).Count
$okCount = @($rows | Where-Object { $_.Estado -eq 'OK' }).Count

$exitCode = 0
if ($warningCount -gt 0) {
    $exitCode = 1
}
if (($expiredCount + $criticalCount) -gt 0) {
    $exitCode = 2
}

Write-Host ''
Write-Host ("Equipo {0} - {1} certificado(s): OK {2}, Aviso {3}, Critico {4}, Caducado {5}" -f `
        $env:COMPUTERNAME, $rows.Count, $okCount, $warningCount, $criticalCount, $expiredCount)

switch ($exitCode) {
    0 {
        Write-Host 'Todo correcto: no hay certificados caducados ni proximos a caducar.' -ForegroundColor Green
    }
    1 {
        Write-Host 'Hay certificados en aviso: renovarlos antes de que caduquen.' -ForegroundColor Yellow
    }
    default {
        Write-Host 'Hay certificados caducados o criticos: un servicio puede fallar ya.' -ForegroundColor Red
    }
}

exit $exitCode

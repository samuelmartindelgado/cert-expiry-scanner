#Requires -Version 5.1

BeforeAll {
    $repositoryRoot = Split-Path -Path $PSScriptRoot -Parent
    $modulePath = Join-Path -Path $repositoryRoot -ChildPath 'lib/CertExpiry.psm1'
    Import-Module -Name $modulePath -Force

    # Fecha fija para que los limites no dependan del dia en que se ejecuten.
    $script:FixedNow = [datetime]::new(2026, 6, 15, 12, 0, 0)
}

Describe 'Get-CertStatus' {
    It 'devuelve OK cuando faltan mas dias que WarnDays' {
        Get-CertStatus -NotAfter $script:FixedNow.AddDays(60) -WarnDays 30 -CriticalDays 7 -Now $script:FixedNow |
            Should -Be 'OK'
    }

    It 'devuelve Aviso cuando quedan menos dias que WarnDays' {
        Get-CertStatus -NotAfter $script:FixedNow.AddDays(15) -WarnDays 30 -CriticalDays 7 -Now $script:FixedNow |
            Should -Be 'Aviso'
    }

    It 'devuelve Critico cuando quedan menos dias que CriticalDays' {
        Get-CertStatus -NotAfter $script:FixedNow.AddDays(3) -WarnDays 30 -CriticalDays 7 -Now $script:FixedNow |
            Should -Be 'Critico'
    }

    It 'devuelve Caducado cuando la fecha ya paso' {
        Get-CertStatus -NotAfter $script:FixedNow.AddDays(-1) -WarnDays 30 -CriticalDays 7 -Now $script:FixedNow |
            Should -Be 'Caducado'
    }

    It 'devuelve Aviso en el limite exacto de WarnDays' {
        Get-CertStatus -NotAfter $script:FixedNow.AddDays(30) -WarnDays 30 -CriticalDays 7 -Now $script:FixedNow |
            Should -Be 'Aviso'
    }

    It 'devuelve Critico en el limite exacto de CriticalDays' {
        Get-CertStatus -NotAfter $script:FixedNow.AddDays(7) -WarnDays 30 -CriticalDays 7 -Now $script:FixedNow |
            Should -Be 'Critico'
    }

    It 'devuelve Aviso justo por encima de CriticalDays' {
        Get-CertStatus -NotAfter $script:FixedNow.AddDays(8) -WarnDays 30 -CriticalDays 7 -Now $script:FixedNow |
            Should -Be 'Aviso'
    }
}

Describe 'Get-CertExpiryReport' {
    It 'se ejecuta sin excepcion' {
        { Get-CertExpiryReport -WarnDays 30 -CriticalDays 7 -StoreName 'My' } | Should -Not -Throw
    }

    It 'devuelve filas con las propiedades esperadas' {
        $rows = @(Get-CertExpiryReport -WarnDays 30 -CriticalDays 7 -StoreName 'My')

        foreach ($row in $rows) {
            $names = @($row.PSObject.Properties.Name)
            $names | Should -Contain 'Almacen'
            $names | Should -Contain 'Asunto'
            $names | Should -Contain 'Emisor'
            $names | Should -Contain 'Caduca'
            $names | Should -Contain 'DiasRestantes'
            $names | Should -Contain 'Estado'
            $names | Should -Contain 'Huella'
            $names | Should -Contain 'UsadoPor'
            $names | Should -Contain 'TieneClavePrivada'

            $row.Estado | Should -BeIn @('Caducado', 'Critico', 'Aviso', 'OK')
            $row.DiasRestantes | Should -BeOfType [int]
            $row.Caduca | Should -BeOfType [datetime]
            $row.UsadoPor | Should -BeOfType [string]
        }
    }

    It 'acepta un almacen que no existe sin fallar' {
        { Get-CertExpiryReport -WarnDays 30 -CriticalDays 7 -StoreName 'NoExisteEsteAlmacen' } | Should -Not -Throw
    }
}

Describe 'Consultas del sistema' {
    It 'Get-RdpCertificateThumbprint no lanza excepcion' {
        { Get-RdpCertificateThumbprint } | Should -Not -Throw
    }

    It 'Get-IisBindingThumbprints no lanza excepcion' {
        { Get-IisBindingThumbprints } | Should -Not -Throw
    }
}

Describe 'ConvertTo-CertHtml' {
    BeforeAll {
        $script:HtmlRows = @(
            [pscustomobject]@{
                Almacen           = 'My'
                Asunto            = 'CN=intranet.example.local'
                Emisor            = 'CN=CA interna de ejemplo'
                Caduca            = $script:FixedNow.AddDays(-5)
                DiasRestantes     = -5
                Estado            = 'Caducado'
                Huella            = 'AABBCCDDEEFF00112233445566778899AABBCCDD'
                UsadoPor          = 'HTTPS 0.0.0.0:443'
                TieneClavePrivada = $true
            }
            [pscustomobject]@{
                Almacen           = 'Remote Desktop'
                Asunto            = 'CN=rdp.example.local'
                Emisor            = 'CN=CA interna de ejemplo'
                Caduca            = $script:FixedNow.AddDays(20)
                DiasRestantes     = 20
                Estado            = 'Aviso'
                Huella            = '11223344556677889900AABBCCDDEEFF00112233'
                UsadoPor          = 'Escritorio remoto'
                TieneClavePrivada = $true
            }
        )
    }

    It 'crea un HTML con el nombre del equipo y el estado Caducado' {
        $path = Join-Path -Path $TestDrive -ChildPath 'report.html'

        ConvertTo-CertHtml -Rows $script:HtmlRows -Path $path

        Test-Path -LiteralPath $path | Should -BeTrue

        $html = Get-Content -LiteralPath $path -Raw
        $html | Should -Match ([regex]::Escape([Environment]::MachineName))
        $html | Should -Match 'Caducado'
        $html | Should -Match 'intranet\.example\.local'
    }

    It 'crea el HTML aunque no haya filas' {
        $path = Join-Path -Path $TestDrive -ChildPath 'vacio.html'

        { ConvertTo-CertHtml -Rows @() -Path $path } | Should -Not -Throw

        Test-Path -LiteralPath $path | Should -BeTrue
    }
}

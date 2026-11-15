# cert-expiry-scanner

[![CI](https://github.com/samuelmartindelgado/cert-expiry-scanner/actions/workflows/ci.yml/badge.svg)](https://github.com/samuelmartindelgado/cert-expiry-scanner/actions/workflows/ci.yml)

Avisa de los certificados **del propio equipo** que van a caducar: los de los
almacenes de la máquina, el que usa el Escritorio remoto y los de los enlaces
HTTPS de IIS.

Es un script de PowerShell **de solo lectura** y **solo local**: no se conecta a
otros equipos, no cambia configuraciones y no necesita módulos externos.

## Por qué importa

Un certificado caducado no avisa: un día el Escritorio remoto deja de conectar,
una web interna enseña un error de certificado o una impresora deja de responder,
y suele pillar a todos por sorpresa. Casi siempre es un certificado que estaba
ahí, funcionando, y que nadie recordaba que caducaba.

Este script mira los certificados que de verdad usa el equipo y avisa con tiempo
(30 días por defecto, 7 para lo crítico) para poder renovarlos con calma.

## Qué revisa

| Origen | Cómo lo lee |
| --- | --- |
| Almacenes de la máquina | `Cert:\LocalMachine\My`, `WebHosting` y `Remote Desktop` (los que no existan se saltan) |
| Escritorio remoto | `Win32_TSGeneralSetting` (`TerminalName='RDP-Tcp'`) vía CIM |
| Enlaces HTTPS de IIS | `netsh http show sslcert` (no hace falta el módulo de IIS) |

Cada fila indica el almacén, el asunto, el emisor, la fecha de caducidad, los días
que quedan, el estado, la huella, si tiene clave privada y **qué servicio lo usa**
(`Escritorio remoto`, `HTTPS 0.0.0.0:443`, ...), para saber qué se romperá.

## Requisitos

- Windows con Windows PowerShell 5.1 o PowerShell 7.
- Sin módulos externos.
- Funciona sin administrador en lo posible: lo que no se pueda leer se omite con
  `try/catch` en lugar de romper la ejecución. Para verlo todo (sobre todo claves
  privadas y algunos almacenes) conviene ejecutarlo como administrador.

## Uso

```powershell
# Revisión normal: 30 días de aviso, 7 de crítico
.\Get-CertExpiry.ps1

# Con más margen y guardando resultados
.\Get-CertExpiry.ps1 -WarnDays 45 -CriticalDays 10 -OutputPath .\salida

# Solo algunos almacenes
.\Get-CertExpiry.ps1 -StoreName 'My', 'WebHosting'
```

| Parámetro | Por defecto | Para qué |
| --- | --- | --- |
| `-WarnDays` | `30` | Días para marcar **Aviso** |
| `-CriticalDays` | `7` | Días para marcar **Critico** |
| `-StoreName` | `My`, `WebHosting`, `Remote Desktop` | Almacenes de `Cert:\LocalMachine` a revisar |
| `-OutputPath` | *(ninguno)* | Carpeta donde escribir `certs.json`, `certs.csv` y `report.html` |

Los certificados ya caducados también se listan siempre (no hace falta ningún
modificador para verlos).

La tabla sale ordenada por `DiasRestantes`, de lo más urgente a lo menos.

### Códigos de salida

| Código | Significado |
| --- | --- |
| `0` | Todo OK |
| `1` | Algún certificado en **Aviso** |
| `2` | Algún certificado **Critico** o **Caducado** |

Sirven para encadenar el script con otras herramientas o para que una tarea
programada quede marcada como fallida.

### Ficheros generados con `-OutputPath`

- `certs.json`: los mismos datos en JSON.
- `certs.csv`: los mismos datos en CSV (Excel).
- `report.html`: informe autónomo, con CSS incluido y sin JavaScript, que se
  puede abrir en cualquier navegador o enviar por correo.

## Ejemplo de salida (datos ficticios)

Equipo `SRV-DEMO`, con `-WarnDays 30 -CriticalDays 7`:

```
Almacen         Asunto                          Caduca               DiasRestantes Estado    UsadoPor              TieneClavePrivada
-------         ------                          ------               ------------- ------    --------              -----------------
My              CN=impresora.example.local      01/10/2026 09:00:00            -45 Caducado                                     False
WebHosting      CN=intranet.example.local       22/11/2026 08:00:00              6 Critico   HTTPS 0.0.0.0:443                True
Remote Desktop  CN=rdp.example.local            05/12/2026 07:30:00             19 Aviso     Escritorio remoto                True
My              CN=srv-demo.example.local       30/08/2027 00:00:00            288 OK                                        True

Equipo SRV-DEMO - 4 certificado(s): OK 1, Aviso 1, Critico 1, Caducado 1
Hay certificados caducados o criticos: un servicio puede fallar ya.
```

Código de salida en ese caso: `2`.

## Qué hacer cuando sale un Aviso

1. Identifica el servicio en la columna `UsadoPor`: si dice `Escritorio remoto`,
   el RDP dejará de funcionar; si dice `HTTPS 0.0.0.0:443`, será esa web.
2. Comprueba la columna `Almacen` y `Huella` para localizar el certificado.
3. Renueva el certificado **antes** de la fecha de `Caduca`:
   - Web interna/IIS: pide el certificado a la CA y vuelve a asignarlo al enlace
     (`netsh http update sslcert` o el asistente de IIS).
   - Escritorio remoto: instala el nuevo certificado en `Remote Desktop` y
     actualiza la huella en la configuración de RDP.
4. Vuelve a ejecutar el script: debe salir `0` y el aviso en verde.

Un **Aviso** con 30 días de margen es el momento ideal para pedir la renovación.
Un **Critico** significa que ya hay que hacerlo hoy.

## Programarlo cada semana

Con el Programador de tareas, por ejemplo un lunes a las 08:00 (ejecutar en una
consola elevada si quieres leer todos los almacenes):

```powershell
schtasks /Create /TN "Revisar certificados" /SC WEEKLY /D MON /ST 08:00 /RU "SYSTEM" /RL HIGHEST ^
  /TR "powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Tools\cert-expiry-scanner\Get-CertExpiry.ps1 -OutputPath C:\Tools\cert-expiry-scanner\salida"
```

Notas:

- `/RU "SYSTEM"` hace que la tarea tenga permisos suficientes para leer todos los
  almacenes. Si prefieres ejecutarla con tu usuario, quita `/RU` y `/RL HIGHEST`.
- Ajusta las rutas a donde tengas el repositorio.
- Si quieres recibir el informe, apunta el `report.html` a una carpeta compartida
  o añade al final un envío de correo.
- El código `1` o `2` hará que la tarea aparezca como "0x1"/"0x2"; es normal, solo
  indica que hay certificados que revisar.

También se puede crear desde la interfaz: *Programador de tareas* → *Crear tarea
básica* → *Semanalmente* → *Iniciar un programa* → `powershell.exe` con los
argumentos anteriores.

## Solo lectura y solo local

- No escribe en el registro ni en la configuración del equipo; solo crea los
  ficheros que pidas con `-OutputPath`.
- No modifica certificados, enlaces ni servicios.
- No se conecta a otros equipos ni a Internet: lee exclusivamente datos locales.
- No incluye nombres reales, IPs ni datos personales: los ejemplos son ficticios.

## Pruebas

```powershell
Invoke-Pester ./tests -Output Detailed
```

Las pruebas cubren los estados y sus límites exactos con una fecha fija, la
ejecución del informe, las consultas al sistema y la generación del HTML.

## Licencia

MIT. Consulta [LICENSE](LICENSE).

---

## English summary

`cert-expiry-scanner` is a read-only PowerShell tool for Windows that warns about
local certificates that are about to expire: machine certificate stores (`My`,
`WebHosting`, `Remote Desktop`), the certificate used by Remote Desktop and IIS
HTTPS bindings (read from `netsh http show sslcert`, no IIS module required).

It prints a table sorted by remaining days and can write `certs.json`,
`certs.csv` and a standalone `report.html`. Exit codes: `0` all good, `1` at
least one warning, `2` at least one critical or expired certificate.

It never modifies the machine, never talks to remote hosts and needs no external
modules. Works on Windows PowerShell 5.1 and PowerShell 7. Licensed under MIT.

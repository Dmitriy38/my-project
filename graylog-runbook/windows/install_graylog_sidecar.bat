@echo off
:: Скрипт запуска компьютера для GPO (Конфигурация компьютера > Сценарии > Запуск).
:: Выполняется от имени КОМПЬЮТЕРА. Токен и адрес замените; реальный токен в Git не коммитить.
set LOG=C:\Windows\Temp\graylog_install.log
sc query graylog-sidecar >nul 2>&1
if %errorlevel% equ 0 exit /b 0

echo %date% %time% start >> %LOG%
set INST=\\FILESERVER\Share\AD_GPO\Graylog_Sidecar\graylog_sidecar_installer_1.5.6-1.exe
if not exist "%INST%" (
  echo installer not found >> %LOG%
  exit /b 1
)

start /wait "" "%INST%" /S -SERVERURL="http://192.0.2.10:9000/api" -APITOKEN="PUT_SIDECAR_TOKEN_HERE"

sc query graylog-sidecar >nul 2>&1
if %errorlevel% neq 0 (
  "C:\Program Files\Graylog\sidecar\graylog-sidecar.exe" -service install >> %LOG% 2>&1
  sc start graylog-sidecar >> %LOG% 2>&1
)
echo %date% %time% done >> %LOG%

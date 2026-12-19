@echo off
chcp 65001 >nul
REM Run as Administrator: right-click → "Run as administrator".

net session >nul 2>&1
if errorlevel 1 (
  echo [X] شغّل هذا الملف كمسؤول: كليك يمين ^> Run as administrator
  pause
  exit /b 1
)

netsh advfirewall firewall delete rule name="Safeer Local Hub 8000" >nul 2>&1
netsh advfirewall firewall add rule name="Safeer Local Hub 8000" dir=in action=allow protocol=TCP localport=8000 profile=private
if errorlevel 1 (
  echo [X] تعذّر إضافة القاعدة.
) else (
  echo [OK] تم السماح بالمنفذ 8000 على الشبكات الخاصة ^(Private^).
  echo      تأكد أن شبكة المحل مضبوطة كـ Private في إعدادات Windows.
)
pause

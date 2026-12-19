@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"

where python >nul 2>nul
if errorlevel 1 (
  echo [X] Python غير مثبت على هذا الجهاز. ثبّت Python 3.11+ ثم أعد المحاولة.
  pause
  exit /b 1
)

if not exist ".env" (
  if exist "config.env.example" copy /y "config.env.example" ".env" >nul
)

python -c "import fastapi, uvicorn, bcrypt, supabase, pyodbc" >nul 2>nul
if errorlevel 1 (
  echo [*] تثبيت المتطلبات لأول مرة...
  python -m pip install -r requirements.txt
  if errorlevel 1 (
    echo [X] فشل تثبيت المتطلبات.
    pause
    exit /b 1
  )
)

echo.
echo  تأكد أن sync_orders_to_fujitsu.py / sync_promos_to_fujitsu.py / sync_direct.py
echo  غير مشغّلين منفصلين على هذا الجهاز — الهب يشغّلهم بنفسه (كاتب واحد لفوجيتسو).
echo.

:loop
python run_hub.py
echo.
echo [!] الهب توقف — إعادة التشغيل خلال 5 ثواني (Ctrl+C للخروج)...
timeout /t 5 /nobreak >nul
goto loop

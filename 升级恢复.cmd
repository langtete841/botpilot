@echo off
chcp 65001 >nul
cd /d "%~dp0"
if not exist "runtime\.runtime\venv\Scripts\python.exe" (
 echo 缺少本机已安装 Python。请保留目录，联系维护者从 BotPilot-Backup 恢复。
 pause
 exit /b 1
)
"runtime\.runtime\venv\Scripts\python.exe" ".bp-update\recovery.py" recover --root "%~dp0."
echo 请查看上述结果。恢复成功后重新打开机器人部署.exe。
pause

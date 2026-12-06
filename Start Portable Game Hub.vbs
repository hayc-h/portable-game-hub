Set shell = CreateObject("WScript.Shell")
scriptPath = CreateObject("Scripting.FileSystemObject").GetParentFolderName(WScript.ScriptFullName) & "\Portable Game Hub.ps1"
command = "powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -STA -File """ & scriptPath & """"
shell.Run command, 0, False

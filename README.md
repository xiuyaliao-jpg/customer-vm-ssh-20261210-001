# 客户宿主机临时 SSH 授权

1. 在客户的 Windows 宿主机上登录客户自己的 Tailscale，向部署人员共享这台电脑。部署人员接受共享。如果本次需要重启宿主机，请在 Windows 的 Tailscale 菜单启用 Run Unattended，并先确认重启后的连接方式。 [Tailscale 设备共享](https://tailscale.com/docs/features/sharing)
2. 解压此包。在客户宿主机上打开管理员 Windows PowerShell 5.1，进入解压目录，运行下面的命令。

   ~~~powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Grant-DeploySsh.ps1
   ~~~

3. 把脚本显示的 SSH target 和 SHA256 主机指纹发给部署人员。客户无需提供 Windows 密码。脚本创建一个 24 小时后到期的本地管理员账号，使用 Windows OpenSSH，仅允许部署人员当前 Tailscale IPv4 地址 100.91.27.70 和包内公钥连接。若部署人员的 Tailscale IP 变更，在首次运行脚本时传入 -OperatorIP 新地址。Windows 的现有 SSH 服务和配置独立保留。
4. 部署人员接受共享后，将下列示例中的 CUSTOMER_TAILSCALE_IP 替换为客户提供的 IP，并在首次连接时核对主机指纹。连接后运行 Get-VM 核对 Hyper‑V 管理权限。

   ~~~powershell
   ssh -t -o IdentitiesOnly=yes -i "$env:USERPROFILE\.ssh\my-customer-20261210-001" -p 22222 vmdeploy001@CUSTOMER_TAILSCALE_IP powershell.exe -NoProfile
   ~~~

交付后，客户可以在同一目录撤销临时 SSH 权限，再从 Tailscale 撤回设备共享。

~~~powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Grant-DeploySsh.ps1 -Revoke
~~~

授权脚本初次运行须在客户本机已有管理员会话中执行。若 OpenSSH Server 安装报告需要重启，请先确认重启安排，之后再次运行。若已有部署资源或专用端口冲突，脚本会停止，保留其他服务的现有配置。

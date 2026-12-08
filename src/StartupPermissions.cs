using System;
using System.Security.Principal;

namespace NikkeCollector
{
    public static class StartupPermissions
    {
        public static void RequireAdministrator()
        {
            using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
            {
                WindowsPrincipal principal = new WindowsPrincipal(identity);
                if (!principal.IsInRole(WindowsBuiltInRole.Administrator))
                {
                    throw new UnauthorizedAccessException("采集器需要管理员权限。" + Environment.NewLine +
                        "请选择「以管理员身份运行」，重新打开采集器。");
                }
            }
        }
    }
}

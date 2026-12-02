//go:build !windows

package mdns

// 非 Windows 平台局域网网卡筛选，排除无 MAC 地址接口与点对点隧道接口。

import "net"

func isLANAdapter(iface net.Interface) bool {
	return len(iface.HardwareAddr) != 0 && iface.Flags&net.FlagPointToPoint == 0
}

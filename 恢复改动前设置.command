#!/bin/zsh
# 恢复「合盖省电设置」改动前的全部电源参数
set -e
echo "需要管理员密码以恢复电源设置..."
sudo /bin/sh -c '/usr/bin/pmset -b powernap 1; /usr/bin/pmset -b tcpkeepalive 1; /usr/bin/pmset -b womp 0; /usr/bin/pmset -b networkoversleep 0; /usr/bin/pmset -b sleep 1; /usr/bin/pmset -b displaysleep 0; /usr/bin/pmset -b lowpowermode 0; /usr/bin/pmset -b standby 1; /usr/bin/pmset -b hibernatemode 3; /usr/bin/pmset -c powernap 1; /usr/bin/pmset -c tcpkeepalive 1; /usr/bin/pmset -c womp 1; /usr/bin/pmset -c networkoversleep 0; /usr/bin/pmset -c sleep 0; /usr/bin/pmset -c displaysleep 0; /usr/bin/pmset -c lowpowermode 0; /usr/bin/pmset -c standby 1; /usr/bin/pmset -c hibernatemode 3'
echo "已恢复为改动前的设置："
/usr/bin/pmset -g custom

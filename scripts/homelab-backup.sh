#!/bin/bash
# 홈랩 백업: 데이터 가져오기 -> 로컬 restic -> S3 복제
# OPS01 /usr/local/sbin/homelab-backup.sh, systemd 타이머로 매일 03:00 실행
# 비밀값(restic 비밀번호, AWS 키, SMB 자격 증명)은 root 전용 파일에만 있고 이 스크립트에는 없음
set -euo pipefail
exec >>/var/log/homelab-backup.log 2>&1
echo "===== $(date '+%F %T') 백업 시작 ====="

# 1) OPS01: Zabbix DB 덤프
mysqldump --single-transaction zabbix | gzip > /backup/dumps/zabbix.sql.gz

# 2) MAIL01: 메일함(+DB/LDAP 덤프), 설정 가져오기
#    MAIL01 쪽 authorized_keys: from="10.10.10.30",command="/usr/bin/rrsync -ro /",restrict (읽기 전용)
rsync -a --delete -e "ssh -i /root/.ssh/id_mail01" root@10.10.10.20:/var/vmail/ /backup/staging/mail01/vmail/
rsync -a --delete -e "ssh -i /root/.ssh/id_mail01" root@10.10.10.20:/etc/ /backup/staging/mail01/etc/

# 3) FW01: pfSense 설정
scp -q -i /root/.ssh/id_fw01 admin@10.10.10.1:/cf/conf/config.xml /backup/staging/fw01/config.xml

# 4) DC01: 시스템 상태 백업 복사본 연결 (이미 연결돼 있으면 건너뜀)
mountpoint -q /mnt/dc01-backup || mount -t cifs '//10.10.10.10/DCBackup$' /mnt/dc01-backup -o ro,credentials=/root/.smb-dc01,vers=3.0

# 5) 로컬 저장소에 백업 + 오래된 스냅샷 정리
source /root/.restic-local.env
restic backup /etc /backup/dumps --tag ops01
restic backup /backup/staging/mail01 --tag mail01
restic backup /backup/staging/fw01 --tag fw01
restic backup /mnt/dc01-backup --tag dc01
restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 3 --prune

# 6) S3로 복제 + 같은 규칙으로 정리
source /root/.restic-s3.env
restic copy
restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 3 --prune

umount /mnt/dc01-backup
date +%s > /var/lib/homelab-backup.last-success
echo "===== $(date '+%F %T') 백업 성공 ====="

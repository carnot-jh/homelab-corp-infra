# DC01 C:\Scripts\dc01-backup.ps1 - 작업 스케줄러로 매일 02:00, SYSTEM 계정으로 실행
# 1) AD 포함 시스템 상태를 전용 디스크(E:)에 백업
wbadmin start systemstatebackup -backupTarget:E: -quiet
# 2) wbadmin 결과는 ACL이 고정돼 공유로 읽을 수 없음 -> 보안 정보 없이(/COPY:DAT) 공유용 폴더로 복사
#    /XD Common: 아래 공유 폴더 복사본을 /MIR가 지우지 않게 제외
robocopy E:\WindowsImageBackup E:\DCExport /MIR /B /COPY:DAT /R:1 /W:1 /NP /XD Common
# 3) 직원 공유 폴더(S: 드라이브)도 같은 곳으로 복사
robocopy C:\Shares\Common E:\DCExport\Common /MIR /B /COPY:DAT /R:1 /W:1 /NP
# E:\DCExport 는 숨김 공유 DCBackup$ (svc-backup 읽기 전용) -> OPS01이 마운트해서 restic으로 백업

# 온프레미스 사내 인프라 홈랩 구축

> 노트북 한 대(VMware Workstation) 위에 **50명 규모 회사의 사내 IT 인프라**를 처음부터 구축하고,
> **장애 복구 시나리오 5개를 직접 일으켜 RTO·RPO를 실측**한 프로젝트입니다.

| 항목 | 내용 |
| --- | --- |
| 기간 | 2026-12-11 ~ 2026-12-19 (7일 구축·측정) |
| 환경 | Windows 노트북 32GB, VMware Workstation Pro 17, VM 6대 (총 약 16GB) |
| 범위 | 방화벽·망 분리, AD/DNS/DHCP/GPO, 메일(AD 연동), 모니터링·알림, 3-2-1 백업(AWS S3), VDI(RDS) |
| 핵심 결과 | 복구 시나리오 **5개 모두 목표 RTO 안에 복구**, S3 백업은 서버 키로 **삭제 불가** 검증 |
| 포트폴리오 PDF | [docs/portfolio.pdf](docs/portfolio.pdf) (7쪽 요약본) |
| 상세 기록 | 일일 구축록·스크린샷·트러블슈팅: 노션 포트폴리오 (링크는 제출 자료 참고) |

---

## 1. 전체 구성

```mermaid
flowchart LR
    Internet((인터넷)) --- WAN
    subgraph FW01["FW01 · pfSense"]
      WAN
    end
    FW01 --- SERVER
    FW01 --- USER
    FW01 --- MGMT
    subgraph SERVER["SERVER 구간 10.10.10.0/24"]
      DC01["DC01 .10<br/>AD·DNS·DHCP·파일 공유"]
      MAIL01["MAIL01 .20<br/>iRedMail (AD 인증)"]
      OPS01["OPS01 .30<br/>Zabbix · restic 백업"]
      VDI01["VDI01 .40<br/>RDS 세션 호스트"]
    end
    subgraph USER["USER 구간 10.10.20.0/24"]
      CL01["CL01<br/>Windows 11 (DHCP)"]
    end
    subgraph MGMT["관리 구간 10.10.99.0/24"]
      ADMIN["관리자 노트북"]
    end
    OPS01 -- "restic copy (HTTPS)" --> S3[("AWS S3 서울<br/>버전관리 + Object Lock 7일")]
```

| VM | OS | 역할 | 사양 |
| --- | --- | --- | --- |
| FW01 | pfSense CE 2.7.2 | 방화벽·라우팅·DNS Resolver·DHCP 릴레이 | 1GB |
| DC01 | Windows Server 2022 | AD DS(`corp.lab.internal`), DNS, DHCP, 파일 공유, GPO | 4GB |
| MAIL01 | Ubuntu 24.04 + iRedMail 1.8.11 | 사내 메일, 웹메일, AD 계정으로 로그인 | 3GB |
| OPS01 | Ubuntu 24.04 | Zabbix 7.0 LTS 모니터링, restic 백업 서버 | 3GB |
| VDI01 | Windows Server 2022 | RDS 세션 기반 VDI, RD Web, RemoteApp | 3GB |
| CL01 | Windows 11 Enterprise | 직원 PC (도메인 가입) | 2GB |

- VLAN 대신 **VMware 가상 네트워크(VMnet)를 구간별로 분리**해 같은 효과를 냈습니다.
- USER 구간은 필요한 포트만 서버로 허용합니다(AD, 메일 587·993, VDI 3389·443). 관리 구간 접근은 차단합니다.

---

## 2. 구축 내용

### 네트워크·방화벽 (FW01)
- 4개 인터페이스(WAN/SERVER/USER/관리). 기본은 차단하고 **필요한 포트만 Alias로 허용**합니다(`AD_TCP`, `MAIL_PORTS`, `VDI_PORTS` 등).
- DNS Resolver 접근 목록, DHCP 릴레이(USER → DC01)를 설정했습니다.

### 계정·정책 (DC01)
- OU를 부서별(IT/Admin/Prod/Workstations)로 나누고 사용자 6명을 만들었습니다. 암호 정책은 10자·복잡성·90일·5회 잠금입니다.
- GPO: USB 저장장치 차단(PC), 부서 공유 드라이브 `S:` 자동 연결(사용자).
- AD 휴지통을 켜서 실수로 지운 계정을 즉시 복구할 수 있게 했습니다.

### 메일 (MAIL01)
- iRedMail(Postfix·Dovecot·Roundcube)을 설치했습니다. **수신자 확인·발신자 검증·로그인을 AD 글로벌 카탈로그(3268)로** 처리하는 하이브리드 연동입니다.
- AD 조회 전용 서비스 계정을 따로 만들었고, 직원은 AD 계정 하나로 PC·메일·VDI를 모두 씁니다.

### 모니터링 (OPS01)
- Zabbix 7.0 LTS로 5대를 감시합니다. 에이전트 포트 10050은 각 서버 방화벽에서 OPS01만 허용합니다.
- 서비스 단위 트리거를 걸었습니다(웹메일 HTTPS, RDP 3389, 백업 26시간 미성공). 사내 메일로 알림을 보냅니다.

### 백업 (3-2-1)
| 대상 | 방식 |
| --- | --- |
| DC01 | `wbadmin` 시스템 상태 + 공유 폴더 → 전용 디스크 → 읽기 전용 숨김 공유 → OPS01이 가져감 |
| MAIL01 | DB·LDAP 덤프 + 메일함, OPS01이 **읽기 전용 SSH 키(rrsync -ro)**로 pull |
| FW01 | `config.xml`을 SSH 키로 pull |
| OPS01 | `/etc` + Zabbix DB 덤프 |

- OPS01이 매일 03:00(systemd 타이머)에 restic 로컬 저장소로 백업하고, `restic copy`로 **AWS S3 서울 리전**에 2차 복사합니다.
- 보존 정책은 일 7 / 주 4 / 월 3개입니다.
- S3: 버전 관리 + **Object Lock(거버넌스 7일)**. 서버에 둔 IAM 키는 이 버킷의 List/Get/Put/Delete만 허용하고 버전 삭제·잠금 우회 권한은 없습니다.
- 백업 서버는 각 서버에서 **읽기만** 할 수 있습니다. 백업 서버가 뚫려도 원본 서버를 망가뜨릴 수 없습니다.

### VDI (VDI01)
- RDS Quick Start(세션 기반): 세션 호스트 + 연결 브로커 + 웹 액세스를 한 대에 배치했습니다.
- AD 그룹 `VDI-Users`만 접속할 수 있습니다. RD Web 포털과 RemoteApp을 검증했습니다.
- 세션 호스트에는 고유 데이터가 없어서(파일은 DC01 공유에 저장) **백업 대신 재배포 절차**로 대체했습니다.

---

## 3. 장애 복구 시나리오 (실측)

| # | 시나리오 | 복구 방법 | 목표 RTO | 실측 RTO |
| --- | --- | --- | --- | --- |
| 1 | 직원이 공유 파일을 영구 삭제 | restic에서 파일 하나만 복원 | 15분 | **약 1분** |
| 2 | 퇴사 처리 중 엉뚱한 AD 계정 삭제 | AD 휴지통 복원 (OU·그룹 그대로) | 30분 | **약 23초** |
| 3 | 메일 서버 디스크 고장 (VM 통째 손실) | 새 VM에 OS·iRedMail 재설치 → 메일함·AD 연동 설정 복원 | 2시간 | **약 1시간 22분** |
| 4 | 랜섬웨어로 로컬 백업까지 손실 | S3 저장소에서만 복원 | 3시간 | **약 1분 12초** |
| 5 | VDI 원격 데스크톱 서비스 중단 | Zabbix 9초 만에 감지·메일 → 서비스 복구 | 1시간 | **약 1분 30초** |

- **RPO 검증(시나리오 3)**: 백업 전 메일은 복구되고 백업 후 메일은 사라졌습니다. 손실 범위가 백업 시점과 정확히 일치했습니다.
- **랜섬웨어 검증(시나리오 4)**: 공격자가 백업 서버의 AWS 키를 훔쳤다고 가정하고 S3 객체 버전 삭제를 시도했습니다. 결과는 `AccessDenied`였고, 객체는 7일간 잠겨 있었습니다.
- 시나리오 3의 RTO는 대부분 설치 시간이었습니다. 다음 개선 대상은 설치 자동화입니다.

---

## 4. 주요 트러블슈팅

| 문제 | 원인 | 해결 |
| --- | --- | --- |
| 통합 백업이 DC01 공유 마운트에서 중단 | DC01 백업 디스크가 재부팅 후 Offline(SAN 정책) → 공유 사라짐 | 디스크 온라인 + `NewDiskPolicy OnlineAll` + 공유 재생성 |
| Zabbix가 DC01 시간차 경고 | NTP 설정에 클라이언트 플래그(0x8) 누락 → 실제로는 CMOS 시계 사용 | `time.google.com,0x8`로 재설정. 모니터링이 장애 전에 먼저 발견 |
| DC01 백업 메타데이터가 SMB에서 permission denied | wbadmin이 ACL을 고정 | `robocopy /B /COPY:DAT`로 보안 정보 없는 복사본을 만들어 공유 |
| RD Web `ERR_SSL_KEY_USAGE_INCOMPATIBLE` | 자동 생성 인증서의 Key Usage 부족 | KeyUsage를 지정한 인증서로 교체 |
| RD Web 화면 안 뜸 | 최신 브라우저 XSLT 비활성, 서버 미패치 | 클라이언트 우회 대신 서버 누적 업데이트 적용 |
| 복구 테스트 준비 중 공유 폴더가 백업에 빠져 있음 | 백업 범위를 시스템 상태로만 잡음 | 공유 폴더 백업 추가. **복구 테스트를 해 봐야 빈틈이 보인다** |

전체 기록은 노션 트러블슈팅 페이지에 날짜별로 있습니다.

---

## 5. 개선할 점

- **알림 경로 이중화**: 알림이 MAIL01을 거쳐 나가서, 메일 서버 장애 중에는 알림도 못 보냅니다. 외부 SMTP나 메신저 알림을 추가할 계획입니다.
- **백업 디스크 상태 감시**: 디스크 오프라인을 백업 실패로 늦게 알았습니다. 볼륨 단위 감시를 추가할 계획입니다.
- **설치 자동화**: MAIL01 재구축 시간을 줄이려고 합니다(스크립트·템플릿 VM).
- 마감 후 확장: Wazuh(SIEM), pfSense 최신 버전 업데이트.

---

## 6. 저장소 구성

```
.
├── README.md
├── docs/
│   └── portfolio.pdf              # 포트폴리오 요약본 (7쪽)
├── scripts/
│   ├── homelab-backup.sh          # OPS01 통합 백업 (가져오기 → restic 로컬 → S3 copy)
│   └── dc01-backup.ps1            # DC01 시스템 상태 + 공유 폴더 백업
└── configs/
    ├── systemd/                   # 매일 03:00 백업 타이머
    ├── postfix/                   # AD 연동: 수신자 확인·발신자 검증 (비밀번호 가림)
    ├── dovecot/dovecot-ldap.conf  # AD 연동: IMAP·웹메일 로그인 (비밀번호 가림)
    └── restic.env.example         # restic 설정 예시 (값은 자리표시자)
```

> 비밀번호, AWS 키, restic 비밀번호, 서비스 계정 비밀번호는 저장소에 포함하지 않았습니다.

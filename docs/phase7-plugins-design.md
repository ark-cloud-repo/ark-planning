# Ark Cloud OS Phase 7 (`v0.5.0`) 아키텍처 및 가산 계약 명세서 — GitOps 플러그인 하네스 · `ext-dns-dhcp` & `ai-jev-mcp` 실연동 · Talos `v1.9.5` Kata MicroVM FaaS · `warm-migrator` 무중단 이관

- **산출물 디렉터리**: `/var/lib/openbot/OpenBot/Shared/ark-design/phase7-arch/` (`ark-planning` 편입 경로: `docs/phase7-plugins-design.md`)
- **계약 기준 베이스라인**: `ark-proto` `origin/main` `v0.4.0` (`713f48c`) → **Phase 7 `v0.5.0` 100% 가산(Additive) 계약** (`buf lint` `STANDARD` & `buf breaking` `FILE` 통과 검증 완료: `ark-proto` `v0.5.0`)
- **정형 검증 아티팩트 (`everystate@0.4.6` 전수 검증 Exit `0` · 골든 `conform` 10종 Exit `0` · 음성 변이 `25 / 25` Exit `12`)**:
  - **Track P7-A/B (`PluginLifecycle`)**: [PluginLifecycle.tla](../specs/tla/PluginLifecycle.tla) / [PluginLifecycle.cfg](../specs/tla/PluginLifecycle.cfg) (`ark-planning` 편입 경로 `../specs/tla/PluginLifecycle.{tla,cfg}`) · 트레이스 3종([plugin_01](../specs/tla/traces/plugin_01_enable_secret_reconcile_and_disable_uninstall.ndjson), [plugin_02](../specs/tla/traces/plugin_02_rapid_disable_reenable_race_blocks_orphan_delete.ndjson), [plugin_03](../specs/tla/traces/plugin_03_jev_adoption_dynamic_routing_and_crash_recovery.ndjson)) · 검증기 [plugin_lifecycle.mjs](../scripts/tla/checks/plugin_lifecycle.mjs) (`PMUT-1..8`)
  - **Track P7-D (`WarmMigration`)**: [WarmMigration.tla](../specs/tla/WarmMigration.tla) / [WarmMigration.cfg](../specs/tla/WarmMigration.cfg) (`ark-planning` 편입 경로 `../specs/tla/WarmMigration.{tla,cfg}`) · 트레이스 4종([migration_01](../specs/tla/traces/migration_01_proxmox_happy_path_cutover_and_complete.ndjson), [migration_02](../specs/tla/traces/migration_02_precutover_rollback_and_orphan_dv_cleanup.ndjson), [migration_03](../specs/tla/traces/migration_03_mac_ip_conflict_fence_and_crash_resume.ndjson), [migration_04](../specs/tla/traces/migration_04_post_cutover_failure_forbids_unsafe_rollback.ndjson)) · 검증기 [warm_migration.mjs](../scripts/tla/checks/warm_migration.mjs) (`WMUT-1..9`)
  - **Track P7-C (`FaasScaleToZero`)**: [FaasScaleToZero.tla](../specs/tla/FaasScaleToZero.tla) / [FaasScaleToZero.cfg](../specs/tla/FaasScaleToZero.cfg) (`ark-planning` 편입 경로 `../specs/tla/FaasScaleToZero.{tla,cfg}`) · 트레이스 3종([faas_01](../specs/tla/traces/faas_01_cold_start_coalescing_and_max_concurrency.ndjson), [faas_02](../specs/tla/traces/faas_02_idle_sweep_race_with_incoming_acquire.ndjson), [faas_03](../specs/tla/traces/faas_03_pod_readiness_timeout_recovery_and_kata_handler.ndjson)) · 검증기 [faas_scale_to_zero.mjs](../scripts/tla/checks/faas_scale_to_zero.mjs) (`FMUT-1..8`)
- **작성자**: Keel Architect (`ark` 구조·계약·경계 설계 & `everystate@0.4.6` 모델 검증)
- **실클러스터 기준 베이스라인 (`origin/main`)**:
  - `ark-os-image` `v0.4.5` (`3fbe90f`, `Talos v1.9.5`, `Kubernetes v1.32.3`, `Flux v2.5.1`, `Kube-OVN v1.13.15`, `KubeVirt v1.4.0`, `CDI v1.61.0`)
  - `ark-control-plane` `v0.4.6` (`b29d4ce`, `#83` Flux 수렴 고아 `HelmRelease` 정리 및 `#84` 드레인 격리 반영)
  - `ark-plugins` `v0.3.2` (`0783fb3`, `ext-dns-dhcp` `1.4.0`, `faas-kata` `0.9.2`, `ai-jev-mcp` `0.6.0`)
  - `ark-migrator` `v0.1.0` (`e680baf`, Rust 워크스페이스 5종 크레이트)
  - `ark-web-console` `v0.4.0` (`8b64e23`, Zero-Green UI + `PluginSlot`/`ExtensionView` 뼈대)
  - 격리 랩 VM `2072` (`ark-lab-01`, `https://192.168.200.72:30443`, `admin`/`admin`, 단일 노드 `8 GiB RAM`, 현재 여유 요청 가능 메모리 `~415.8 MiB`)

> [!IMPORTANT]
> **DBaaS 명시적 제외 및 Phase 8 이관 (Explicit Out-of-Scope / Deferred to Phase 8)**
> 관리형 데이터베이스 확장(**DBaaS**: PostgreSQL/Redis Operator, 백업·복제 토폴로지, DB 프로비저닝 RPC 및 UI)은 사용자 지시에 따라 **Phase 7 범위에서 전면 제외(Deferred to Phase 8)**한다. Phase 7에서는 어떠한 DBaaS 관련 Protobuf 메시지, 매니페스트, Helm 차트, 스텁 코드도 추가하지 않는다.

---

## 1. 핵심 요약 및 구조 설계 후보 비교 (`poteto-mode`)

**내장 공식 카탈로그(`go:embed`) + 전용 Flux `Kustomization/ark-plugins`(`./plugins`, `wait: false`, `prune: true`, `timeout: 5m`) + 쓰기 전용 K8s `Secret`(`ark-plugins`) 난수 롤아웃 논스 + Phase 6 `#83`/`#84` 무사전변이 Flux 수렴 고아 `HelmRelease` 정리를 결합해 진짜 원클릭 GitOps 플러그인 하네스를 완성하고, 그 위에 최소 권한(`NetworkPolicy` 컨트롤 플레인 단독 인그레스 + Fail-Closed Bearer 인증 + K8s 쓰기 권한 최소화)으로 `ext-dns-dhcp` 실시간 서브넷 임대 동기화, `ai-jev-mcp` 무중단·무유출 하네스 전환, Talos `v1.9.5` 단일 `kata` 핸들러 규격의 `faas-kata` MicroVM 서버리스, 그리고 K8s RBAC `0`개 분리형 Rust `warm-migrator` Proxmox/NBD/CDI 무중단 VM 이관을 단일 일관된 계약으로 통합한다.**

```mermaid
flowchart TB
    UI["ark-web-console<br/>[EXTENSIONS] / Inspector Tabs / Cmd+K"] -->|"ConnectRPC v0.5.0<br/>(WatchPlugins / WatchFaasFunctions / WatchMigrations)"| CP["ark-control-plane (ark-system)<br/>Embedded Catalog + Lease GitEngine + ClusterSyncer"]
    CP -->|"Lease 원자 커밋<br/>(평문 시크릿 0건, 난수 secret-revision 논스만 기록)"| GIT[("state.git<br/>./plugins/.gitkeep<br/>./plugins/<id>/helmrelease.yaml")]
    CP -->|"쓰기 전용 Secret 업서트<br/>(prune: disabled)"| SEC["Secret/ark-plugins/<br/>ark-plugin-<id>-secrets"]
    GIT -->|"Flux ark-plugins Kustomization<br/>(timeout: 5m, prune: true, wait: false)"| HR["Flux HelmRelease (ark-plugins)<br/>HelmRepository: oci://ghcr.io/ark-cloud-repo/charts"]
    HR --> P_DNS["ext-dns-dhcp (:8091)<br/>Bearer + NetPol + RBAC 0개"]
    HR --> P_JEV["ai-jev-mcp (:8093)<br/>Bearer + NetPol + Gemini/Det"]
    HR --> P_FAAS["faas-kata (:8092)<br/>Namespaced Role + RuntimeClass->kata"]
    HR --> P_MIG["warm-migrator (:8090)<br/>Rust Engine + RBAC 0개 + PVC"]
    CP -->|"서브넷 NIC 임대 브리지"| P_DNS
    CP -->|"동적 jevbridge 라우터<br/>(Harness Ready 우선 -> Legacy 폴백)"| P_JEV
    CP -->|"함수 CRUD / Invoke 프록시"| P_FAAS
    CP -->|"MAC/IP 예약 펜스 + 단발성 CDI 토큰<br/>+ 원자 GitOps VM 컷오버"| P_MIG
    P_MIG -->|"PVEAPIToken + TCP NBD Pull/Push"| PVE["외부 Proxmox VE / VMware / OpenStack"]
    P_MIG -->|"스트리밍 HTTPS 업로드"| CDI["cdi-uploadproxy.cdi.svc:443<br/>-> ark-images DataVolume"]
```

### 1.1 경계 A — GitOps 플러그인 하네스, 쓰기 전용 시크릿 격리 & `ark-proto` `v0.5.0` 하위 호환 계약 표면

- **후보 A1 (채택: `go:embed` 카탈로그 + `./plugins` 전용 Flux `Kustomization` + 난수 논스 분리형 쓰기 전용 K8s `Secret` + `#83`/`#84` 수렴 후 고아 정리 + 형제 ConnectRPC 서비스 분리)**:
  - `ark-control-plane` 바이너리에 공식 4종 `plugin.yaml`(`ext-dns-dhcp`, `ai-jev-mcp`, `faas-kata`, `warm-migrator`)을 `go:embed`로 내장하고 `--plugins-dir` 지정 시 파일시스템 매니페스트로 오버레이한다. `state.git` 초기화 및 하우스키핑 시 `plugins/.gitkeep`을 항상 유지해 모든 플러그인이 비활성화된 상태에서도 `Kustomization/ark-plugins`(`path: ./plugins`)가 디렉터리 부재 오류 없이 `Ready=True`를 유지한다.
  - 시크릿(`GEMINI_API_KEY`, `POWERDNS_API_KEY`, `TECHNITIUM_TOKEN`, `PVE_API_TOKEN_SECRET`, 내부 자동 발급 `*_AUTH_TOKEN`)은 오직 `Secret/ark-plugins/ark-plugin-<id>-secrets`(`kustomize.toolkit.fluxcd.io/prune: disabled`)에만 기록한다. 시크릿 회전 시 파드 재시작을 유도하기 위해 시크릿의 평문이나 비솔트 해시(`sha256(secret)`은 짧은 토큰에 대한 오프라인 사전 공격 위험 존재) 대신 **128비트 CSPRNG 불투명 회전 논스(`ark.cloud/secret-revision: rev-<hex>`)**만 `HelmRelease.spec.values.podAnnotations`에 기록한다(`ZeroPlaintextSecretsInGitAndRpc`).
  - `DisablePlugin`은 커밋 전 라이브 `HelmRelease`를 절대 수정하지 않으며(`NeverPreCommitLiveHelmMutation`), `plugins/<id>/helmrelease.yaml` 삭제 커밋 후 `IsPathDeletedAndConverged`가 확정된 뒤에만 잔류 고아 `HelmRelease`를 조건부(`UID`+`ResourceVersion`) 정리한다(`OrphanUninstallRequiresFluxConvergence`).
  - **형제 ConnectRPC 서비스 분리(`PluginConfigService`, `DnsDhcpService`, `FaasService`, `MigrationService`)**: `ark-control-plane` `origin/main`(`pkg/server/handlers.go:38-46`)의 `services` 구조체는 `arkv1connect.UnimplementedPluginServiceHandler`를 임베드하지 않는다. 따라서 기존 `PluginService`의 5개 RPC 시그니처는 100% 그대로 보존(메시지 필드만 가산)하고 신규 RPC를 형제 서비스로 분리함으로써, `ark-proto` `v0.5.0`이 `main`에 먼저 머지되거나 `ark-control-plane`이 P7-A~D 분할 PR로 순차 머지될 때 CI 컴파일 깨짐을 원천 차단한다.
- **후보 A2 (기각: 커밋 전 라이브 `HelmRelease` 선패치, `state.git` 내 시크릿 해시/암호문 저장, 기존 `PluginService`에 신규 RPC 직접 추가)**:
  - 커밋 실패 시 라이브 플러그인이 비정상 언인스톨(`PMUT-1`)되고, `PluginService` 인터페이스 메서드 추가 즉시 `ark-control-plane` `main` 빌드가 깨진다.

| 평가 항목 | 후보 A1 (전용 `./plugins` GitOps + 난수 논스 K8s Secret + `#83` 수렴 정리 + 형제 서비스) | 후보 A2 (사전 라이브 패치 + Git 시크릿 해시 + `PluginService` 메서드 확장) |
| :--- | :---: | :---: |
| 호스트 볼륨 마운트 없이 단일 바이너리 부팅 즉시 공식 플러그인 노출 | ✓ | — |
| `state.git` 및 모든 RPC 응답 내 시크릿 정보 유출 `0`비트 보장 | ✓ | — |
| 빠른 `Disable -> Enable` 토글 경합 시 활성 `HelmRelease` 오삭제 차단 (`PMUT-2/3`) | ✓ | — |
| `ark-proto` `v0.5.0` 선머지 시 `ark-control-plane` `v0.4.6` `main` 무중단 컴파일 호환 | ✓ | — |

### 1.2 경계 B — `ext-dns-dhcp` 컨트롤 플레인 브리지 & VM `2072` `ai-jev-mcp` 무중단·무유출 전환

- **후보 B1 (채택: K8s RBAC `0`개 `ext-dns-dhcp` 푸시 브리지 + `Ready` 게이트 기반 동적 `jevbridge.Router` 및 인클러스터 메모리 시크릿 이관)**:
  - `ext-dns-dhcp` 파드에서 클러스터 전역 `ClusterRole`을 제거(`automountServiceAccountToken: false`, K8s API 권한 `0`개)하고, 이미 인메모리 `SharedInformer` 캐시를 보유한 `ark-control-plane`이 테넌트 서브넷·워크로드 NIC `(Hostname, IP, MAC, CIDR, Gateway)` 스냅샷을 조합하여 Bearer 인증된 `GET /status`, `POST /preview`, `POST /sync`로 전달한다.
  - `jevbridge.Router`는 `ai-jev-mcp`가 Git에서 활성화되었더라도 **파드와 `HelmRelease`가 실제 `Ready=True`에 도달하기 전(`RECONCILING` 구간)에는 기존 `--jev-mcp-url` 폴백을 유지**하고, `Ready=True` 및 시크릿 존재가 확인된 직후에만 `http://ai-jev-mcp.ark-plugins.svc.cluster.local:8093/mcp`로 원자 전환한다(`JevRouteConsistency`, `LegacyJevNeverRetiredBeforeHarnessActive`).
- **후보 B2 (기각: `ext-dns-dhcp`에 클러스터 전역 `pods/services/configmaps` 읽기 `ClusterRole` 유지 + 활성화 즉시 `ark-plugins` 엔드포인트로 라우팅 전환)**:
  - 플러그인 침해 시 타 네임스페이스 `ConfigMap` 열람 위험이 생기고, 차트 이미지 풀/기동 수십 초 동안 `Cmd+K` AI 컴파일이 끊긴다(`PMUT-7`).

| 평가 항목 | 후보 B1 (RBAC `0`개 컨트롤 플레인 브리지 + `Ready` 확인 후 동적 Jev 라우팅) | 후보 B2 (`ext-dns-dhcp` 전역 `ClusterRole` + 활성화 즉시 Jev 라우팅 전환) |
| :--- | :---: | :---: |
| `ext-dns-dhcp` 파드의 쿠버네티스 API 권한 `0`개 격리 | ✓ | — |
| VM `2072` 수동 `ai-jev-mcp` → `ark-plugins` 전환 중 `Cmd+K` 다운타임 `0`초 | ✓ | — |
| `GEMINI_API_KEY` 로그·표준출력·Git·RPC 평문 노출 `0`건 | ✓ | — |

### 1.3 경계 C — `faas-kata` 인클러스터 `KubernetesBackend` 동시성 제어 & Talos `v1.9.5` `kata` 핸들러 규격

- **후보 C1 (채택: `ark-plugins` 네임스페이스 한정 `Role` + 분리된 콜드스타트 컨텍스트·대기자 스윕 가드·2단계 `EndpointSlice` 준비 확인·타임아웃 `0` 롤백 + Talos `v1.9.5` `kata` 핸들러 매핑)**:
  - 기존 `faas-kata` 차트의 클러스터 전역 `deployments` 쓰기 `ClusterRole`을 폐기하고 **`ark-plugins` 네임스페이스 한정 `Role`**(`arkfunctions`, `deployments`, `deployments/scale`, `services`, `pods`, `endpoints`, `endpointslices`)과 읽기 전용 `ClusterRole`(`runtimeclasses` `get, list, watch`)로 축소한다.
  - 기존 `scaler.go` 정밀 감사에서 발견한 3가지 실환경 경합 결함을 근본 해결한다:
    1. **리더 호출자 연결 끊김 시 팔로워 동반 실패 및 MicroVM 영구 누수 차단 (`FMUT-7`)**: 첫 호출자의 요청 `ctx`가 아니라 액티베이터 소유의 독립 타임아웃 컨텍스트(`coldStartTimeout = 45s`)로 `KubernetesBackend.Start`를 실행한다.
    2. **콜드스타트 타임아웃·샌드박스 실패 시 `Deployment` `replicas=0` 즉시 복원 (`FMUT-6`)**: 준비 타임아웃이나 `RunPodSandbox` 오류 발생 시 `starting=false` 해제 전에 반드시 `Deployment/fn-<name>`을 `replicas=0`으로 되돌려 뒤늦게 뜬 고아 MicroVM 누수를 막는다(`NoOrphanMicroVmOnFailureOrZero`).
    3. **`PodReady` + `EndpointSlice` 2단계 확인 및 깨어난 합류 대기자(`pendingWaiters`) 보호 (`FMUT-3`, `FMUT-5`)**: Kube-OVN/kube-proxy 서비스 엔드포인트 전파 전 `502` 오류를 막기 위해 `EndpointSlice` 준비 주소 `>= 1` 확인 후 슬롯을 개방하며, 합류 대기자가 슬롯을 획득하기 전 `SweepIdle`이 파드를 가로채 내리지 못하도록 `pendingWaiters == 0` 가드를 강제한다.
  - **검증된 Talos `v1.9.5` `siderolabs/kata-containers:3.3.0` 제약 반영**: `10-kata-containers.part`가 등록하는 유일한 containerd 핸들러인 **`kata`**에 맞춰 기본 `RuntimeClass/kata`(`handler: kata`)와 호환 별칭 `RuntimeClass/kata-clh`(`handler: kata`), `RuntimeClass/kata-qemu`(`handler: kata`)를 렌더링한다(`values.yaml`에서 오버라이드 가능).
- **후보 C2 (기각: 전역 `deployments` `ClusterRole` 유지 + 요청 `ctx` 직결 `Start(ctx)` + `handler: kata-clh` 고정)**:
  - 액티베이터 침해 시 `kube-system`/`ark-system` Deployment 변조가 가능하고, Talos `v1.9.5`에서 `runtime handler "kata-clh" not found`로 샌드박스 생성이 100% 실패한다(`FMUT-8`).

| 평가 항목 | 후보 C1 (네임스페이스 `Role` + 분리 컨텍스트/`0` 롤백/`EndpointSlice` + `handler: kata`) | 후보 C2 (전역 `ClusterRole` + 호출자 `ctx` 직결 + `handler: kata-clh`) |
| :--- | :---: | :---: |
| `kube-system` / `ark-system` 워크로드 변조 권한 원천 차단 | ✓ | — |
| 콜드스타트 중 첫 호출자 취소 또는 타임아웃 시 고아 MicroVM 누수 `0`건 | ✓ | — |
| Talos `v1.9.5` (`siderolabs/kata-containers:3.3.0`) 실클러스터 즉시 기동 | ✓ | — |

### 1.4 경계 D — `warm-migrator` (`ark-migrator`) 실행 경계: 분리형 무권한 I/O 엔진 vs K8s 직접 쓰기 엔진

- **후보 D1 (채택: K8s RBAC `0`개 Rust 블록 스트리밍 엔진 + `ark-control-plane` MAC/IP 펜스·단발성 CDI 업로드 토큰·원자 GitOps VM 컷오버)**:
  - `ark-plugins`에 배포되는 Rust `ark-migrator` 파드는 `automountServiceAccountToken: false`(K8s API 권한 `0`개), `PSA: baseline`(`privileged: false`, `hostPath` 없음, `devices.kubevirt.io/kvm` 미요구 — VM `2072`처럼 중첩 KVM이 `0`인 환경에서도 `LIBGUESTFS_BACKEND=direct` + `force_tcg` 폴백으로 정상 스케줄링)으로 동작한다.
  - `ark-control-plane`이 **(1) 소스 VM의 `(MAC, StaticIP)` 예약 펜스 선점(`MacIpConflictFenceSafety`)**, **(2) `ark-images` 내 스테이징 `DataVolume` 생성 및 단발성 `UploadTokenRequest` 발급**, **(3) `VirtIOInject` 및 SHA-256 검증 완료 후 `state.git`에 동일 MAC·IP·vCPU·RAM·서브넷·스토리지 풀을 보존한 타겟 `VirtualMachine` 원자 커밋(`CutoverBoot`)**을 전담한다.
  - `CutoverBoot` 진입 전 실패·중단 시 스테이징 `DataVolume`을 먼저 완전 삭제한 뒤에만 `RolledBack`으로 전이하고 소스 VM을 무손실 재기동하며(`OrphanDataVolumeCleanupOnAbort`), `CutoverBoot` 진입 후에는 자동 롤백을 영구 차단해 스플릿 브레인을 막는다(`NoSplitBrainActiveVm`, `RollbackOnlyWhenSourceUntouched`).
- **후보 D2 (기각: `ark-migrator` 파드에 KubeVirt/Kube-OVN/CDI `ClusterRole` 및 `state.git` 직접 커밋 권한 부여)**:
  - 단일 리더 `ark-gitengine-lock` Lease 및 3-Stage Defense를 우회하여 네이티브 GitOps 트랜잭션과 MAC/IP 충돌을 일으키고(`WMUT-7`), 외부 하이퍼바이저와 통신하는 파드에 클러스터 제어 권한을 노출한다.

| 평가 항목 | 후보 D1 (RBAC `0`개 Rust I/O 엔진 + 컨트롤 플레인 펜스·단발성 CDI 토큰·GitOps 컷오버) | 후보 D2 (`ark-migrator` 직접 K8s/Git 쓰기 권한 보유) |
| :--- | :---: | :---: |
| 외부 하이퍼바이저 연결 파드의 K8s API 권한 `0`개 격리 | ✓ | — |
| 이관 중 네이티브 `CreateWorkload` / `StagedTransaction`과의 MAC·IP 충돌 원천 차단 | ✓ | — |
| 체크포인트 JSON 내 하이퍼바이저 토큰·CDI 토큰 저장 `0`건 (`WMUT-9`) | ✓ | — |
| 중첩 KVM 미활성 단일 노드 랩(VM `2072`, `kvm: 0`) `PSA: baseline` 100% 기동 | ✓ | — |

---

## 2. 가산 Protobuf / ConnectRPC `v0.5.0` 계약 명세 (`buf lint` & `buf breaking` 검증 완료)

> [!NOTE]
> 아래 3개 `.proto` 파일(`ark-proto` `v0.5.0`: `proto/ark/v1/common.proto`, `proto/ark/v1/plugin.proto`, `proto/ark/v1/migration.proto`)과 `schemas/plugin-manifest.schema.json`은 `ark-proto` `origin/main`(`v0.4.0`, `713f48c`) 대비 `buf lint`(`STANDARD`) 및 `buf breaking`(`FILE`)을 오류 `0`건으로 통과했음을 실측 확인하였다.

### 2.1 `proto/ark/v1/common.proto` — `ActionType` 감사 이벤트 가산 항목 (`30..39`)

기존 `0..29` 필드는 무수정 유지하고 아래 `30..39`만 끝에 가산한다:

```protobuf
  ACTION_TYPE_ENABLE_PLUGIN = 30;
  ACTION_TYPE_DISABLE_PLUGIN = 31;
  ACTION_TYPE_CONFIGURE_PLUGIN = 32;
  ACTION_TYPE_SYNC_DNS_DHCP = 33;
  ACTION_TYPE_CREATE_FAAS_FUNCTION = 34;
  ACTION_TYPE_UPDATE_FAAS_FUNCTION = 35;
  ACTION_TYPE_DELETE_FAAS_FUNCTION = 36;
  ACTION_TYPE_START_MIGRATION = 37;
  ACTION_TYPE_CUTOVER_MIGRATION = 38;
  ACTION_TYPE_ROLLBACK_MIGRATION = 39;
```

### 2.2 `proto/ark/v1/plugin.proto` — 런타임 상태·쓰기 전용 시크릿 인디케이터 가산 및 `PluginConfigService` · `DnsDhcpService` · `FaasService`

- **보안 불변식**: `PluginSecretKeyStatus`는 시크릿 키 이름(`key`), 설정 여부(`configured`), 필수 여부(`required`), 설명(`description`), 갱신 시각(`updated_at`)만 반환하며 **어떠한 경우에도 시크릿 값을 담는 문자열/바이트 필드를 정의하지 않는다**. 시크릿 입력은 `EnablePluginRequest.secret_values`와 `UpdatePluginConfigRequest.secret_values`(Write-Only)로만 수신한다.

```protobuf
syntax = "proto3";

package ark.v1;

import "ark/v1/common.proto";
import "google/protobuf/timestamp.proto";

enum PluginStatus {
  PLUGIN_STATUS_UNSPECIFIED = 0;
  PLUGIN_STATUS_AVAILABLE = 1;
  PLUGIN_STATUS_RECONCILING = 2;
  PLUGIN_STATUS_ACTIVE = 3;
  PLUGIN_STATUS_DEGRADED = 4;
  PLUGIN_STATUS_DISABLED = 5;
}

message SidebarMenuHook {
  string id = 1;
  string label = 2;
  string icon = 3;
  string route_path = 4;
  uint32 order = 5;
}

message InspectorTabHook {
  string id = 1;
  string target_domain = 2;
  string label = 3;
  string schema_ref = 4;
}

message PluginUiHooks {
  repeated SidebarMenuHook sidebar_menu = 1;
  repeated InspectorTabHook inspector_tabs = 2;
  string settings_schema_json = 3;
}

message PluginSecretKeyStatus {
  string key = 1;
  bool configured = 2;
  bool required = 3;
  string description = 4;
  google.protobuf.Timestamp updated_at = 5;
}

message PluginManifest {
  string id = 1;
  string display_name = 2;
  string version = 3;
  string description = 4;
  string chart_ref = 5;
  PluginStatus status = 6;
  repeated string required_capabilities = 7;
  PluginUiHooks ui_hooks = 8;
  string config_json = 9;
  string status_detail = 10;
  uint32 ready_pods = 11;
  uint32 desired_pods = 12;
  repeated PluginSecretKeyStatus secret_keys = 13;
  string active_endpoint = 14;
  bool helm_release_ready = 15;
  google.protobuf.Timestamp last_reconciled_at = 16;
}

message ListPluginsRequest {}

message ListPluginsResponse {
  repeated PluginManifest plugins = 1;
}

message GetPluginRequest {
  string id = 1;
}

message GetPluginResponse {
  PluginManifest plugin = 1;
}

message EnablePluginRequest {
  string id = 1;
  string config_json = 2;
  map<string, string> secret_values = 3;
}

message EnablePluginResponse {
  PluginManifest plugin = 1;
  MutationReceipt receipt = 2;
}

message DisablePluginRequest {
  string id = 1;
  bool purge_secrets = 2;
}

message DisablePluginResponse {
  PluginManifest plugin = 1;
  MutationReceipt receipt = 2;
}

message WatchPluginsRequest {}

message WatchPluginsResponse {
  WatchEventType event_type = 1;
  PluginManifest plugin = 2;
}

service PluginService {
  rpc ListPlugins(ListPluginsRequest) returns (ListPluginsResponse);
  rpc GetPlugin(GetPluginRequest) returns (GetPluginResponse);
  rpc EnablePlugin(EnablePluginRequest) returns (EnablePluginResponse);
  rpc DisablePlugin(DisablePluginRequest) returns (DisablePluginResponse);
  rpc WatchPlugins(WatchPluginsRequest) returns (stream WatchPluginsResponse);
}

message UpdatePluginConfigRequest {
  string id = 1;
  string config_json = 2;
  map<string, string> secret_values = 3;
  repeated string delete_secret_keys = 4;
}

message UpdatePluginConfigResponse {
  PluginManifest plugin = 1;
  MutationReceipt receipt = 2;
}

service PluginConfigService {
  rpc UpdatePluginConfig(UpdatePluginConfigRequest) returns (UpdatePluginConfigResponse);
}

message DnsDhcpLeaseEntry {
  string hostname = 1;
  string ip_address = 2;
  string mac_address = 3;
  string subnet_id = 4;
  string subnet_cidr = 5;
  string gateway_ip = 6;
  uint32 ttl_seconds = 7;
  string workload_id = 8;
}

message DnsDhcpTargetStatus {
  string target = 1;
  bool configured = 2;
  bool synced = 3;
  uint32 status_code = 4;
  string message = 5;
}

message GetDnsDhcpStatusRequest {
  string tenant_id = 1;
}

message GetDnsDhcpStatusResponse {
  string zone = 1;
  uint32 lease_count = 2;
  uint32 last_serial = 3;
  repeated DnsDhcpTargetStatus targets = 4;
  google.protobuf.Timestamp last_synced_at = 5;
  string last_error = 6;
}

message PreviewDnsDhcpSyncRequest {
  string tenant_id = 1;
  string subnet_id = 2;
  string zone_override = 3;
}

message PreviewDnsDhcpSyncResponse {
  string zone = 1;
  uint32 serial = 2;
  repeated DnsDhcpLeaseEntry leases = 3;
  string kea_config_json = 4;
  string coredns_zone = 5;
  string powerdns_rrsets_json = 6;
}

message TriggerDnsDhcpSyncRequest {
  string tenant_id = 1;
  string subnet_id = 2;
  string zone_override = 3;
}

message TriggerDnsDhcpSyncResponse {
  string zone = 1;
  uint32 serial = 2;
  uint32 lease_count = 3;
  repeated DnsDhcpTargetStatus targets = 4;
  google.protobuf.Timestamp synced_at = 5;
  MutationReceipt receipt = 6;
}

service DnsDhcpService {
  rpc GetDnsDhcpStatus(GetDnsDhcpStatusRequest) returns (GetDnsDhcpStatusResponse);
  rpc PreviewDnsDhcpSync(PreviewDnsDhcpSyncRequest) returns (PreviewDnsDhcpSyncResponse);
  rpc TriggerDnsDhcpSync(TriggerDnsDhcpSyncRequest) returns (TriggerDnsDhcpSyncResponse);
}

enum FaasFunctionPhase {
  FAAS_FUNCTION_PHASE_UNSPECIFIED = 0;
  FAAS_FUNCTION_PHASE_SCALED_TO_ZERO = 1;
  FAAS_FUNCTION_PHASE_COLD_STARTING = 2;
  FAAS_FUNCTION_PHASE_READY = 3;
  FAAS_FUNCTION_PHASE_SCALING_DOWN = 4;
  FAAS_FUNCTION_PHASE_DEGRADED = 5;
}

message FaasEnvVar {
  string name = 1;
  string value = 2;
}

message FaasFunction {
  string name = 1;
  string image = 2;
  string runtime_class_name = 3;
  string resolved_runtime_handler = 4;
  uint32 idle_ttl_seconds = 5;
  uint32 max_concurrency = 6;
  uint32 min_replicas = 7;
  uint32 max_replicas = 8;
  repeated FaasEnvVar env = 9;
  FaasFunctionPhase phase = 10;
  uint32 ready_replicas = 11;
  uint32 desired_replicas = 12;
  uint32 active_requests = 13;
  uint64 cold_starts = 14;
  uint64 coalesced_waits = 15;
  string endpoint = 16;
  string status_detail = 17;
  google.protobuf.Timestamp last_used_at = 18;
  google.protobuf.Timestamp created_at = 19;
}

message ListFaasFunctionsRequest {}
message ListFaasFunctionsResponse { repeated FaasFunction functions = 1; }

message GetFaasFunctionRequest { string name = 1; }
message GetFaasFunctionResponse { FaasFunction function = 1; }

message CreateFaasFunctionRequest {
  string name = 1;
  string image = 2;
  string runtime_class_name = 3;
  uint32 idle_ttl_seconds = 4;
  uint32 max_concurrency = 5;
  repeated FaasEnvVar env = 6;
}
message CreateFaasFunctionResponse {
  FaasFunction function = 1;
  MutationReceipt receipt = 2;
}

message UpdateFaasFunctionRequest {
  string name = 1;
  string image = 2;
  string runtime_class_name = 3;
  uint32 idle_ttl_seconds = 4;
  uint32 max_concurrency = 5;
  repeated FaasEnvVar env = 6;
}
message UpdateFaasFunctionResponse {
  FaasFunction function = 1;
  MutationReceipt receipt = 2;
}

message DeleteFaasFunctionRequest { string name = 1; }
message DeleteFaasFunctionResponse { MutationReceipt receipt = 1; }

message InvokeFaasFunctionRequest {
  string name = 1;
  bytes payload = 2;
  string content_type = 3;
  uint32 timeout_ms = 4;
}
message InvokeFaasFunctionResponse {
  uint32 status_code = 1;
  bytes body = 2;
  string content_type = 3;
  uint32 duration_ms = 4;
  bool cold_started = 5;
}

message WatchFaasFunctionsRequest {}
message WatchFaasFunctionsResponse {
  WatchEventType event_type = 1;
  FaasFunction function = 2;
  string deleted_name = 3;
}

service FaasService {
  rpc ListFaasFunctions(ListFaasFunctionsRequest) returns (ListFaasFunctionsResponse);
  rpc GetFaasFunction(GetFaasFunctionRequest) returns (GetFaasFunctionResponse);
  rpc CreateFaasFunction(CreateFaasFunctionRequest) returns (CreateFaasFunctionResponse);
  rpc UpdateFaasFunction(UpdateFaasFunctionRequest) returns (UpdateFaasFunctionResponse);
  rpc DeleteFaasFunction(DeleteFaasFunctionRequest) returns (DeleteFaasFunctionResponse);
  rpc InvokeFaasFunction(InvokeFaasFunctionRequest) returns (InvokeFaasFunctionResponse);
  rpc WatchFaasFunctions(WatchFaasFunctionsRequest) returns (stream WatchFaasFunctionsResponse);
}
```

### 2.3 `proto/ark/v1/migration.proto` — 신규 `MigrationService` (7개 RPC)

원문 전체는 `ark-proto` `v0.5.0`의 `proto/ark/v1/migration.proto`와 100% 동일하다:
- **RPC 목록 (`ark.v1.MigrationService`)**:
  1. `DiscoverSourceVms(DiscoverSourceVmsRequest) returns (DiscoverSourceVmsResponse)`: `MigrationEndpointAuth`(`use_stored_plugin_secret` 또는 단발성 write-only `token_id`/`token_secret`, `ca_pem`, `tls_fingerprint_sha256`, `allow_private_lan`)로 소스 하이퍼바이저 VM 인벤토리 조회.
  2. `StartMigration(StartMigrationRequest) returns (StartMigrationResponse)`: MAC/IP 예약 펜스 선점, 스테이징 `DataVolume` 할당, `Inventory -> BaseCopy -> DeltaSync` 비동기 실행 착수 (`auto_cutover = false` 기본값에서 `DeltaSync` 수렴 후 `ready_for_cutover = true` 상태로 대기).
  3. `ListMigrations(ListMigrationsRequest) returns (ListMigrationsResponse)`
  4. `GetMigration(GetMigrationRequest) returns (GetMigrationResponse)`
  5. `AdvanceMigrationCutover(AdvanceMigrationCutoverRequest) returns (AdvanceMigrationCutoverResponse)`: `CutoverQuiesce`(소스 VM 정상 종료 + 최종 더티 블록 플러시) → `VirtIOInject`(VirtIO 드라이버 주입 및 SHA-256 검증 CDI 업로드 완료) → `CutoverBoot`(`state.git`에 MAC/IP/vCPU/RAM/서브넷/스토리지 풀 보존 타겟 VM 원자 커밋 및 부팅) 실행.
  6. `RollbackMigration(RollbackMigrationRequest) returns (RollbackMigrationResponse)`: `source_vm_untouched == true` 구간에서만 허용; 스테이징 `DataVolume` 완전 삭제 후 소스 VM 재기동 및 MAC/IP 펜스 해제.
  7. `WatchMigrations(WatchMigrationsRequest) returns (stream WatchMigrationsResponse)`: ConnectRPC 서버 스트리밍(폴링 금지).

### 2.4 `schemas/plugin-manifest.schema.json` — 가산 업데이트

`ark-proto` `v0.5.0`의 `schemas/plugin-manifest.schema.json`과 같이 기존 3종 `plugin.yaml`을 100% 통과시키면서 아래 두 항목만 가산한다:
1. `spec.requiredCapabilities.items.enum`에 `"warm-migration"`, `"cdi-upload"` 추가 (`ark-control-plane/pkg/plugins/scanner.go`의 `validCapabilities` 맵 동시 갱신).
2. `spec.secrets` 선택적 배열 추가 (`key: ^[A-Z][A-Z0-9_]{1,63}$`, `required: bool`, `autoGenerate: bool`, `description: string`):
   - `autoGenerate: true` 시크릿(내부 Bearer 인증 토큰: `EXT_DNS_DHCP_AUTH_TOKEN`, `JEV_MCP_AUTH_TOKEN`, `FAAS_KATA_AUTH_TOKEN`, `MIGRATOR_AUTH_TOKEN`)은 플러그인 최초 활성화 시 컨트롤 플레인이 32바이트 CSPRNG hex 토큰을 자동 생성하여 K8s `Secret`에 저장한다.
   - `config_json` 내부에 `spec.secrets[].key`와 일치(대소문자·언더스코어 정규화 포함)하는 키가 전달되면 즉시 `INVALID_ARGUMENT: SECRET_IN_PLAINTEXT_CONFIG_FORBIDDEN`으로 거부한다.

---

## 3. Track P7-A 상세 설계 — Real GitOps Plugin Harness

### 3.1 부트스트랩 매니페스트 및 Flux GitOps 파이프라인 (`ark-os-image`)

1. **`bootstrap/stage-3-ark-core/ark-core.yaml` 가산 리소스**:
   - **`Namespace/ark-plugins`**:
     ```yaml
     apiVersion: v1
     kind: Namespace
     metadata:
       name: ark-plugins
       labels:
         ark.cloudos.io/managed: "true"
         pod-security.kubernetes.io/enforce: baseline
         pod-security.kubernetes.io/audit: baseline
         pod-security.kubernetes.io/warn: baseline
       annotations:
         kustomize.toolkit.fluxcd.io/prune: disabled
     ```
   - **`HelmRepository/flux-system/ark-official-plugins`**:
     ```yaml
     apiVersion: source.toolkit.fluxcd.io/v1
     kind: HelmRepository
     metadata:
       name: ark-official-plugins
       namespace: flux-system
     spec:
       type: oci
       interval: 24h
       url: oci://ghcr.io/ark-cloud-repo/charts
     ```
   - **최소 권한 RBAC (`Role/ark-plugins/ark-plugins-manager` & `Role/flux-system/ark-flux-kustomization-reader`)**:
     - `Role/flux-system/ark-flux-kustomization-reader`의 `kustomizations` `patch` `resourceNames`를 `["ark-tenants", "ark-storage-infra", "ark-storage-clusters", "ark-plugins"]`로 확장한다.
     - `Role/ark-plugins/ark-plugins-manager`(바인딩 주체: `SA/ark-system/ark-control-plane` 단독):
       - `""` `secrets`: `["get", "list", "watch", "create", "update", "patch", "delete"]` (`ark-plugins` 네임스페이스 한정 — 타 네임스페이스 `secrets` 접근 권한 `0`건!)
       - `""` `pods`, `services`: `["get", "list", "watch"]`
       - `helm.toolkit.fluxcd.io` `helmreleases`: `["get", "list", "watch", "patch", "delete"]` (`#83` 수렴 후 고아 `HelmRelease` 정리 전용)
       - `faas.ark.cloudos.io` `arkfunctions`: `["get", "list", "watch"]` (FaaS 상태 스트리밍 관측용)
2. **`bootstrap/stage-3-ark-core/receiver.yaml` 가산 리소스**:
   - **`Kustomization/flux-system/ark-plugins`**:
     ```yaml
     apiVersion: kustomize.toolkit.fluxcd.io/v1
     kind: Kustomization
     metadata:
       name: ark-plugins
       namespace: flux-system
       annotations:
         ark.cloudos.io/reconcile-mode: webhook-targeted
     spec:
       dependsOn:
         - name: ark-stage-3-ark-core
       interval: 24h
       retryInterval: 1m
       timeout: 5m
       prune: true
       wait: false
       path: ./plugins
       sourceRef:
         kind: GitRepository
         name: ark-state-git
     ```
   - **`Receiver/flux-system/ark-tenant-webhook`**: `annotations["ark.cloudos.io/path-scope"]: "tenants/,storage/,plugins/"`로 갱신하고 `spec.resources`에 `Kustomization/ark-plugins`를 추가한다.
   - **`pkg/dagverify/validator.go` 동기화**: `validateFluxKustomizationReaderRBAC`에 `"ark-plugins"` 허용, `validatePluginHarnessContracts` 추가(`Namespace/ark-plugins` `baseline` PSA + `prune: disabled`, `HelmRepository/ark-official-plugins` `type: oci`, `Kustomization/ark-plugins` `dependsOn: [ark-stage-3-ark-core]`, `timeout <= 10m`, `prune: true`, `wait: false`, `Role/ark-plugins/ark-plugins-manager` 최소 권한 검증).

### 3.2 `ark-control-plane` 플러그인 매니저 (`pkg/plugins/`) & `#83`/`#84` 수렴 정리 규격

1. **내장 카탈로그 + `--plugins-dir` 오버레이 (`pkg/plugins/catalog.go`)**:
   - `//go:embed embedded/*/plugin.yaml`로 공식 4종 매니페스트를 내장한다.
   - 기동 순서: `LoadEmbeddedCatalog(store)` → `--plugins-dir != ""`이면 `ScanAndRegister(pluginsDir, store)`로 덮어쓰기 → `EnsurePluginsGitSeed(ctx)`로 `state.git`에 `plugins/.gitkeep` 보장(레거시 `tenants/system/plugins/*.yaml` 더미 `ConfigMap`은 무해 무시, 신규 쓰기는 전량 `plugins/<id>/helmrelease.yaml` 사용) → `RehydratePluginsFromGitAndK8s(ctx)`.
2. **`plugins/<id>/helmrelease.yaml` 렌더링 규격 (`pkg/plugins/manifests.go`)**:
   - `PluginGitPath(id) == "plugins/" + id + "/helmrelease.yaml"`, `PluginsGitKeepPath == "plugins/.gitkeep"`.
   - 렌더링되는 `HelmRelease`:
     ```yaml
     apiVersion: helm.toolkit.fluxcd.io/v2
     kind: HelmRelease
     metadata:
       name: <id>
       namespace: ark-plugins
       labels:
         ark.cloudos.io/managed: "true"
         ark.cloud/plugin-id: <id>
     spec:
       interval: 24h
       timeout: 5m
       suspend: false
       chart:
         spec:
           chart: <chartName>
           version: <chartVersion>
           sourceRef:
             kind: HelmRepository
             name: ark-official-plugins
             namespace: flux-system
       install:
         crds: CreateReplace
         remediation:
           retries: 3
       upgrade:
         crds: CreateReplace
         remediation:
           retries: 3
       values:
         podAnnotations:
           ark.cloud/secret-revision: <opaque-128bit-nonce>
         auth:
           existingSecret: ark-plugin-<id>-secrets
         # settingsSchema 검증을 통과한 비시크릿 config_json 매핑 값만 병합
     ```
3. **Lease 직렬화 Enable / UpdatePluginConfig / Disable 및 `#83`/`#84` 고아 `HelmRelease` 정리**:
   - **`EnablePlugin` / `UpdatePluginConfig`**:
     1. `config_json`을 플러그인 `settingsSchema`로 검증하고, `spec.secrets` 키가 `config_json`에 섞여 있으면 즉시 `SECRET_IN_PLAINTEXT_CONFIG_FORBIDDEN`으로 거부한다.
     2. `Secret/ark-plugins/ark-plugin-<id>-secrets`(`labels: {ark.cloudos.io/managed: "true", ark.cloud/plugin-id: <id>}`, `annotations: {kustomize.toolkit.fluxcd.io/prune: "disabled", ark.cloud/secret-revision: "rev-<random16hex>"}`)에 `autoGenerate: true` 토큰(미존재 시 생성) 및 요청 `secret_values`를 업서트한다.
     3. `engine.CommitWithLeaseCheck` 내부에서 `plugins/<id>/helmrelease.yaml`을 원자 커밋하고, 인메모리 상태를 `PLUGIN_STATUS_RECONCILING`(이미 `HelmRelease`가 최신 세대 `Ready=True`이면 `ACTIVE`)으로 갱신한 뒤 `FluxNotifier`로 `ark-plugins` 즉시 재조정을 트리거한다.
   - **`DisablePlugin` (`NeverPreCommitLiveHelmMutation` + `OrphanUninstallRequiresFluxConvergence`)**:
     1. `engine.CommitWithLeaseCheck` 획득 후 읽기 전용 `PreflightPluginUninstall`(`HelmRelease/ark-plugins/<id>`가 존재할 경우 `ark.cloudos.io/managed=true` 및 `kustomize.toolkit.fluxcd.io/name=ark-plugins` 소유권만 확인, **커밋 전 라이브 객체 수정 `0`건**)을 수행한다.
     2. `BundleOp{Path: "plugins/<id>/helmrelease.yaml", Delete: true}`를 커밋한다(`plugins/.gitkeep`은 유지).
     3. 라이브 `HelmRelease`나 파드가 남아 있는 동안에는 `PLUGIN_STATUS_RECONCILING`(`status_detail: "Uninstalling HelmRelease"`), 모두 제거되면 `PLUGIN_STATUS_DISABLED`로 전환한다. `req.purge_secrets == true`이면 커밋 성공 직후 `Secret/ark-plugins/ark-plugin-<id>-secrets`를 UID 조건부 삭제한다.
     4. 하우스키핑 및 Informer 수렴 콜백의 `ReconcileDisabledPluginHelmReleases(ctx)`:
        - `engine.WithLease(ctx, ...)` 아래에서 `cur := engine.CurrentTreeFiles()`에 `plugins/<id>/helmrelease.yaml`이 존재하지 않음을 재확인한다(빠른 `Disable -> Enable` 재활성화 경합 차단!).
        - `ReadFluxPluginConvergence(ctx)`로 `GitRepository/ark-state-git` 및 `Kustomization/ark-plugins`가 `Ready=True`, `!Suspended`, `!Reconciling`, `!Stalled`, `ObservedGeneration == Generation`임을 확인한다.
        - `engine.IsPathDeletedAndConverged("plugins/<id>/helmrelease.yaml", conv.GitRevisionSHA, conv.AppliedRevisionSHA, conv.AttemptedRevisionSHA)`가 `Converged == true`일 때만 잔류 고아 `HelmRelease/ark-plugins/<id>`를 RFC 6902 `uid`+`resourceVersion` 테스트 패치(일시중지 해제) 및 `DeleteOptions.Preconditions{UID, ResourceVersion}`으로 안전 제거한다.
4. **`ClusterSyncer` 실시간 감시 & `WatchPlugins` 스트리밍 (`pkg/k8s/informer.go`)**:
   - `ark-plugins` 네임스페이스 전용 Filtered Informer Factory로 `HelmRelease`, `Pod`, `Secret`(메타데이터·데이터 키 목록만 추출하고 시크릿 바이트 값은 캐시 구조체에 복사하지 않음!)을 감시한다.
   - 단조 증가 시퀀스(`pluginRuntimeSeqByID[id]`)로 `(status, helm_release_ready, ready_pods, desired_pods, status_detail, secret_keys)`를 계산해 `WatchPlugins` 구독자에 실시간 `WATCH_EVENT_TYPE_UPSERT`를 푸시한다.

### 3.3 격리 랩 VM `2072` (`ark-lab-01`, `8 GiB RAM`) 메모리 예산 설계

실측 기준 VM `2072`는 `csi-driver-nfs` 활성 상태에서 `7,160,025,344 B (94%)`가 요청되어 여유 요청 가능 메모리가 **`~415.8 MiB`**이다. 4개 플러그인을 동시에 활성화해도 `Pending (Insufficient memory)`이 절대 발생하지 않도록 각 차트 기본 `resources`를 아래와 같이 정밀 산정한다:

| 컴포넌트 (`ark-plugins`) | CPU Request / Limit | Memory Request / Limit | 런타임 메모리 제어 | VM `2072` 순증가량 |
| :--- | :---: | :---: | :--- | :---: |
| `ext-dns-dhcp` (`1.5.0`) | `15m` / `200m` | **`24Mi`** / `64Mi` | `GOMEMLIMIT=48MiB` | `+24 MiB` |
| `ai-jev-mcp` (`0.7.0`) | `20m` / `250m` | **`32Mi`** / `96Mi` | `GOMEMLIMIT=80MiB` *(레거시 `ark-system/ai-jev-mcp` 퇴역 시 기존 파드분 상쇄)* | `+32 MiB` *(퇴역 후 순증 `<= 0`)* |
| `faas-kata` 액티베이터 (`1.0.0`) | `20m` / `250m` | **`32Mi`** / `128Mi` | `GOMEMLIMIT=96MiB` *(유휴 함수 파드 `replicas: 0` → `0 MiB`; 활성 함수 파드 `64Mi`)* | `+32 MiB` *(활성 함수당 `+64 MiB`)* |
| `warm-migrator` (`0.2.0`) | `25m` / `500m` | **`48Mi`** / `512Mi` | Rust `4 MiB` 청크 스트리밍(평시 RSS `< 16 MiB`, `virt-v2v` 실행 시 버스트) | `+48 MiB` |
| **4종 동시 활성화 합계** | **`80m`** | **`136Mi`** | VM `2072` 여유 `415.8 MiB` 대비 **`~280~344 MiB` 여유 헤드룸 유지** | **`+136 MiB` (레거시 퇴역 시 `~72 MiB`)** |

---

## 4. Track P7-B 상세 설계 — `ext-dns-dhcp` & `ai-jev-mcp` 실클러스터 통합

### 4.1 `ext-dns-dhcp` (`v1.5.0`) — Fail-Closed Bearer 인증 · `NetworkPolicy` · `status/preview/sync` & 서브넷 임대 브리지

1. **`ark-plugins/ext-dns-dhcp` 서비스 하드닝 (`cmd/syncer/main.go`, `pkg/syncer/{handler,client,types}.go`)**:
   - **Fail-Closed Bearer 인증**: `EXT_DNS_DHCP_AUTH_TOKEN`(기본 `EXT_DNS_DHCP_REQUIRE_AUTH=true`) 환경변수를 `Secret/ark-plugins/ark-plugin-ext-dns-dhcp-secrets`에서 주입받는다. `GET /healthz`만 kubelet 프로브용 비인증(`{"status":"ok","service":"ext-dns-dhcp"}`)으로 두고, `GET /status`·`POST /preview`·`POST /sync`는 `crypto/subtle.ConstantTimeCompare`로 `Authorization: Bearer <token>`을 검증한다(토큰 미설정 시 `503`, 불일치 시 `401`).
   - **HTTP & 외부 타겟 SSRF 방어**: 요청 본문 `http.MaxBytesReader` `1 MiB` 상한, `ReadTimeout: 10s`, `WriteTimeout: 15s`, `IdleTimeout: 60s`, 외부 Kea/PowerDNS/Technitium 클라이언트 리다이렉트 금지(`http.ErrUseLastResponse`) 및 클라우드 메타데이터(`169.254.0.0/16`, `fe80::/10`)·루프백(`127.0.0.0/8`, `::1`)·K8s Pod/Service CIDR(`10.244.0.0/16`, `10.96.0.0/12`, `100.64.0.0/16`) 차단.
   - **3개 인증 엔드포인트 계약**:
     - `GET /status`: 외부 타겟 설정 여부(`coredns: true`, `kea: keaUrl != ""`, `powerdns: powerdnsUrl != ""`, `technitium: technitiumUrl != ""` — **API 키/토큰 값 절대 미포함**), 마지막 동기화 `zone`, 단조 증가 SOA `serial`, `leaseCount`, `targets` 결과, `lastSyncedAt`, `lastError` 반환.
     - `POST /preview`: `ValidateSyncRequest` + `BuildKeaDHCP4` + `BuildCoreDNSZone` + `BuildPowerDNSRRsets`를 순수 메모리에서 생성해 반환(외부 서버 호출 `0`건).
     - `POST /sync`: 아티팩트 생성 및 외부 서버 푸시 수행 후 `sync.RWMutex` 보호 인메모리 최근 동기화 스냅샷과 단조 증가 SOA `serial` 갱신.
2. **`ark-plugins/ext-dns-dhcp/charts/ext-dns-dhcp` (`1.5.0`) 차트 및 `plugin.yaml` 변경**:
   - `plugin.yaml`: `version: 1.5.0`, `spec.helmChart.version: 1.5.0`, `spec.secrets`에 `EXT_DNS_DHCP_AUTH_TOKEN`(`autoGenerate: true`), `POWERDNS_API_KEY`(`required: false`), `TECHNITIUM_TOKEN`(`required: false`) 선언.
   - `templates/networkpolicy.yaml` 신설: `ark-system` 네임스페이스의 `app: ark-control-plane` 파드에서 오는 TCP `8091` 인그레스만 허용(`Ingress` 기본 차단).
   - `templates/rbac.yaml`: `ServiceAccount`에 `automountServiceAccountToken: false` 설정, 불필요했던 클러스터 전역 `ClusterRole`/`ClusterRoleBinding` 기본 비활성화(`rbac.clusterRead: false` 기본값 → K8s API 권한 `0`개).
   - `templates/deployment.yaml`: `securityContext`(`runAsNonRoot: true`, `runAsUser: 65532`, `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`, `capabilities.drop: ["ALL"]`) 및 `secretKeyRef`(`EXT_DNS_DHCP_AUTH_TOKEN`, `POWERDNS_API_KEY` optional, `TECHNITIUM_TOKEN` optional) 주입.
3. **`ark-control-plane` 서브넷 임대 브리지 (`pkg/plugins/dnsbridge/bridge.go`)**:
   - `BuildTenantLeaseSnapshot(store, tenantID, subnetFilter, zoneOverride)`: `store.ListSubnets` 및 `store.ListWorkloads`에서 유효 IPv4·MAC이 할당된 모든 VM/Pod NIC를 수집해 정규화 DNS-1123 호스트명(`<workload-name>` 또는 다중 NIC 시 `<workload-name>-<nic-name>`), `IP`, `MAC`, `SubnetCIDR`, `Gateway`, 결정론적 `SubnetID`(VLAN ID 우선, `0`이면 정렬 순번 `1..N`)로 변환한다.
   - `DnsDhcpService.{GetDnsDhcpStatus, PreviewDnsDhcpSync, TriggerDnsDhcpSync}`를 처리하며, `ext-dns-dhcp` 플러그인이 `PLUGIN_STATUS_ACTIVE`일 때는 테넌트 워크로드/서브넷 Git 커밋 직후 비동기 디바운스(`500ms`) 백그라운드 자동 동기화도 함께 수행한다.

### 4.2 `ai-jev-mcp` (`v0.7.0`) 하네스 관리 전환, 동적 `jevbridge.Router` & VM `2072` 무유출 시크릿 이관

1. **`ark-plugins/ai-jev-mcp` (`0.7.0`) 차트 및 매니페스트 정비**:
   - `plugin.yaml`: `version: 0.7.0`, `spec.helmChart.version: 0.7.0`, `spec.secrets`에 `JEV_MCP_AUTH_TOKEN`(`autoGenerate: true`), `GEMINI_API_KEY`(`required: false`) 선언.
   - `charts/ai-jev-mcp/templates/deployment.yaml`: 비루트 `65532` `readOnlyRootFilesystem: true` `securityContext` 명시, `GOMEMLIMIT=80MiB`, `resources.requests.memory: 32Mi` 반영 (`networkpolicy.yaml`의 `ark-control-plane` 단독 인그레스는 기존 `0.6.0` 규격 유지).
2. **동적 `jevbridge.Router` (`ark-control-plane/pkg/jevbridge/router.go`)**:
   ```text
   CompileIntent(ctx, tenant, prompt)
     |-- [1순위: Harness Active]
     |     조건: state.git에 plugins/ai-jev-mcp/helmrelease.yaml 존재
     |           AND ClusterSyncer 관측 HelmRelease/ark-plugins/ai-jev-mcp Ready=True (ready_pods >= 1)
     |           AND Secret/ark-plugins/ark-plugin-ai-jev-mcp-secrets 내 JEV_MCP_AUTH_TOKEN 존재
     |     대상: http://ai-jev-mcp.ark-plugins.svc.cluster.local:8093/mcp (Bearer: Secret JEV_MCP_AUTH_TOKEN)
     |
     |-- [2순위: Legacy CLI/Env Fallback (전환 과도기 RECONCILING 포함)]
     |     조건: 1순위 미충족 AND --jev-mcp-url (ARK_JEV_MCP_URL) 비공백
     |     대상: ARK_JEV_MCP_URL (Bearer: ARK_JEV_MCP_TOKEN)
     |
     +-- [3순위: 내장 결정론적 EN/KO 컴파일러 폴백]
           조건: 엔드포인트 미구성 또는 5xx / 전송 계층 단절 (errMCPFallback)
   ```
   - `PluginManifest("ai-jev-mcp").active_endpoint` 필드에 현재 활성 라우트(`"http://ai-jev-mcp.ark-plugins.svc.cluster.local:8093/mcp"`, `"legacy-fallback"`, 또는 `"deterministic-local"`)를 표시한다(토큰 값은 절대 미포함).
3. **VM `2072` `GEMINI_API_KEY` 무유출(Zero-Secret-Leak) 이관 프로토콜**:
   - 현재 VM `2072`의 `ark-system/ai-jev-mcp` 파드에 주입된 `GEMINI_API_KEY`를 **표준출력·로그·임시 파일·Git·채팅에 단 1바이트도 출력하지 않고** 클러스터 내부 API 파이프라인으로만 `Secret/ark-plugins/ark-plugin-ai-jev-mcp-secrets`에 복사한다:
     1. 롤아웃 스크립트가 클러스터 내부 메모리 파이프에서 기존 `ark-system`의 `ai-jev-mcp` 소스(`Secret` 또는 `Deployment` env)로부터 `GEMINI_API_KEY` 바이트만 추출하고 새 32바이트 난수 `JEV_MCP_AUTH_TOKEN`과 함께 `Secret/ark-plugins/ark-plugin-ai-jev-mcp-secrets`(`kustomize.toolkit.fluxcd.io/prune: disabled`)로 직접 `apply`한다(`>/dev/null`, 값 출력 `0`건).
     2. `PluginService.EnablePlugin({id: "ai-jev-mcp"})` 호출 → 컨트롤 플레인이 기존 `Secret/ark-plugins/ark-plugin-ai-jev-mcp-secrets`의 `GEMINI_API_KEY`(`configured: true`)와 `JEV_MCP_AUTH_TOKEN`(`configured: true`)을 보존한 채 `plugins/ai-jev-mcp/helmrelease.yaml`을 커밋한다.
     3. `WatchPlugins`에서 `ai-jev-mcp`가 `PLUGIN_STATUS_ACTIVE`(`helm_release_ready: true`, `ready_pods: 1`, `active_endpoint: "http://ai-jev-mcp.ark-plugins.svc.cluster.local:8093/mcp"`)에 도달하고 `IntentService.CompileIntent` 라이브 호출이 정상 성공함을 확인한 **직후에만**(`LegacyJevNeverRetiredBeforeHarnessActive`) 레거시 수동 `Deployment/ark-system/ai-jev-mcp` 및 `Service/ark-system/ai-jev-mcp`를 제거한다.

---

## 5. Track P7-C 상세 설계 — `faas-kata` Real Kubernetes + Talos `v1.9.5` Kata MicroVM FaaS

### 5.1 검증된 Talos `v1.9.5` `siderolabs/kata-containers:3.3.0` 런타임 제약 및 `RuntimeClass` 계약

> [!WARNING]
> **검증된 Talos `v1.9.5` (`release-1.9`) 외부 제약**:
> Talos 공식 시스템 확장 `siderolabs/kata-containers:3.3.0`은 호스트에 `cloud-hypervisor`, `virtiofsd`, `containerd-shim-kata-v2`를 설치하고 `/etc/cri/conf.d/10-kata-containers.part`를 통해 containerd 런타임 핸들러를 오직 **`kata`** 하나만 등록한다(`11-kata-qemu.part` 및 `kata-clh`/`kata-qemu` containerd 핸들러는 Talos `release-1.9`에 존재하지 않음). 따라서 `RuntimeClass.handler`에 `kata-clh`나 `kata-qemu`를 그대로 적으면 containerd가 `runtime handler not found`로 샌드박스 생성을 거부한다.

1. **`faas-kata` 차트 (`1.0.0`) `values.yaml` 및 `templates/runtimeclass.yaml` 기본 매핑**:
   ```yaml
   # faas-kata/charts/faas-kata/values.yaml (RuntimeClass 섹션)
   runtimeClasses:
     create: true
     defaultRuntimeClassName: kata
     handlers:
       kata: kata
       kata-clh: kata
       kata-qemu: kata
     nodeSelector:
       node-role.cloudos.io/compute: "true"
   ```
   - `templates/runtimeclass.yaml`은 3개의 `RuntimeClass`를 렌더링하되 기본 핸들러를 모두 Talos `v1.9.5` 실존 핸들러인 **`kata`**로 매핑한다:
     - `RuntimeClass/kata` → `handler: {{ .Values.runtimeClasses.handlers.kata | default "kata" }}` (`kata`)
     - `RuntimeClass/kata-clh` → `handler: {{ index .Values.runtimeClasses.handlers "kata-clh" | default "kata" }}` (`kata`)
     - `RuntimeClass/kata-qemu` → `handler: {{ index .Values.runtimeClasses.handlers "kata-qemu" | default "kata" }}` (`kata`)
   - 이로써 신규 기본값(`runtimeClassName: kata`)과 기존 API/매니페스트 호환 이름(`kata-clh`, `kata-qemu`) 모두가 Talos `v1.9.5` 위에서 Cloud Hypervisor 기반 Kata MicroVM(`containerd-shim-kata-v2`)으로 즉시 기동되며, 별도 멀티-심 클러스터에서는 `values.yaml`만으로 핸들러를 개별 지정할 수 있다(`TalosV195KataHandlerCompatibility`).
2. **`ark-os-image` Talos 이미지 확장 및 `/dev/kvm` 사전 감지**:
   - `ark-os-image/imager/schematic.yaml`, `imager/talos-profile.yaml`, `pkg/dagverify/validator.go`의 공식 확장 목록에 `siderolabs/kata-containers`를 추가하여 차기 ISO/업그레이드 이미지가 Cloud Hypervisor Kata 심을 기본 포함하도록 구성한다.
   - 중첩 가상화(`nested KVM`)가 꺼진 단일 노드 테스트 VM(예: `devices.kubevirt.io/kvm == 0` 상태인 랩 VM)에서 함수를 호출할 경우 무한 대기 대신 `KubernetesBackend`가 파드 이벤트(`FailedCreatePodSandBox` / `/dev/kvm` 부재) 또는 `RuntimeClass` 미설치를 즉시 감지해 `Deployment`를 `replicas=0`으로 롤백하고 `FAILED_PRECONDITION: KATA_RUNTIME_OR_KVM_UNAVAILABLE` 상세 사유를 반환한다.

### 5.2 인클러스터 `KubernetesBackend` 및 `Activator` 동시성 하드닝 (`ark-plugins/faas-kata`)

1. **네임스페이스 격리 RBAC (`templates/rbac.yaml`) & `NetworkPolicy` (`templates/networkpolicy.yaml`)**:
   - `ServiceAccount/ark-plugins/faas-kata`:
     - **`Role/ark-plugins/faas-kata-manager`** (`ark-plugins` 네임스페이스 단독):
       - `faas.ark.cloudos.io`: `arkfunctions`, `arkfunctions/status` (`get, list, watch, create, update, patch, delete`)
       - `apps`: `deployments`, `deployments/scale` (`get, list, watch, create, update, patch, delete`)
       - `""`: `services` (`get, list, watch, create, update, patch, delete`), `pods`, `endpoints` (`get, list, watch`)
       - `discovery.k8s.io`: `endpointslices` (`get, list, watch`)
     - **`ClusterRole/faas-kata-runtimeclass-reader`** (클러스터 읽기 전용):
       - `node.k8s.io`: `runtimeclasses` (`get, list, watch`)
   - **`NetworkPolicy` 2종**:
     1. `faas-kata-control-plane-only`: 액티베이터 파드(`:8092`) 인그레스를 `ark-system`의 `app: ark-control-plane`으로만 제한.
     2. `faas-kata-functions-activator-only`: 함수 MicroVM 파드(`faas.ark.cloudos.io/managed: "true"`, `:8080`) 인그레스를 `ark-plugins`의 `app.kubernetes.io/name: faas-kata` 액티베이터 파드로만 제한(플러그인 간 횡적 접근 차단).
   - **Fail-Closed Bearer 인증**: `FAAS_KATA_AUTH_TOKEN`(`Secret/ark-plugins/ark-plugin-faas-kata-secrets`)으로 `/healthz` 외 전 라우트(`GET/POST /functions`, `GET/PUT/DELETE /functions/{name}`, `GET /functions/{name}/status`, `POST /invoke/{name}`, `POST /sweep`)를 보호한다.
2. **`KubernetesBackend` (`pkg/scaler/k8s_backend.go`) 리소스 조정 및 동시성 보장**:
   - **기동 시 클러스터 재수화 (`Rehydrate`)**: `ark-plugins` 내 모든 `ArkFunction` CR과 `Deployment/fn-<name>`을 읽어 인메모리 레지스트리, 현재 `replicas`(`0` 또는 `1`), `resolvedHandler`, `lastUsed = now()`를 복구한다(`CrashActivator -> RehydrateActivatorFromK8s`).
   - **함수 CRUD**:
     - `ArkFunction/ark-plugins/<name>` 생성/패치 후 `ownerReferences`가 설정된 `Service/ark-plugins/fn-<name>`(`:8080`)과 `Deployment/ark-plugins/fn-<name>`(`replicas: 0`, `runtimeClassName: <rc>`, `automountServiceAccountToken: false`, `securityContext` non-root/drop-ALL)을 생성/업데이트한다.
     - `Delete`: `active == 0 && !starting && !stopping && pendingWaiters == 0`을 확인(미충족 시 `409 Conflict: FUNCTION_BUSY`)한 뒤 `ArkFunction/<name>`을 삭제하여 소유된 `Deployment`·`Service`·`Pod`를 원자 정리한다.
   - **`0 -> 1` 콜드스타트 합류(Coalescing) 및 타임아웃 복구**:
     - 첫 호출자가 `starting = true`, `startCh = make(chan struct{})`를 설정하고 **액티베이터 루트 컨텍스트에서 파생된 독립 타임아웃 컨텍스트(`context.WithTimeout(a.baseCtx, coldStartTimeout)`, 기본 `45s`)**로 백그라운드 `Start` 고루틴을 기동한 뒤, 본인을 포함한 모든 합류 호출자는 `pendingWaiters++` 상태로 `select { case <-startCh: ... case <-reqCtx.Done(): ... }`에서 대기한다(`ColdStartCoalescingSingleScaleUp`).
     - `KubernetesBackend.Start`는 `Deployment/fn-<name>`의 `spec.replicas = 1` 패치 → 비종료 파드 `PodReady == True` 확인 → `EndpointSlice`(`kubernetes.io/service-name=fn-<name>`) `ready == true` 주소 `>= 1` 확인의 **2단계 준비 완료** 후에만 `replicas = 1`을 게시한다(`ActiveExecutionRequiresReadyMicroVm`).
     - 준비 실패 또는 타임아웃 시 **반드시 `Deployment/fn-<name>` `spec.replicas = 0` 롤백 패치를 완료한 뒤** `starting = false`를 해제하고 `startCh`를 닫는다(`NoOrphanMicroVmOnFailureOrZero`).
   - **`1 -> 0` 유휴 스윕 (`SweepIdle`)**:
     - `st.replicas > 0 && st.active == 0 && st.pendingWaiters == 0 && !st.starting && !st.stopping && now.Sub(st.lastUsed) >= st.spec.IdleTTL`일 때만 `st.stopping = true`로 전환해 `Deployment/fn-<name>`을 `replicas = 0`으로 내린다(`NeverSweepWhileActiveOrStarting`).

---

## 6. Track P7-D 상세 설계 — `warm-migrator` (`ark-migrator` `v0.2.0`) & 원자적 GitOps VM 컷오버

### 6.1 Rust `ark-migrator` (`v0.2.0`) 하드닝 및 실프로토콜 엔진

1. **Axum HTTP 서버 보안 하드닝 (`crates/migrator-cli/src/server.rs`)**:
   - **Fail-Closed Bearer 인증 미들웨어**: `MIGRATOR_AUTH_TOKEN` 환경변수(필수, `--allow-unauthenticated` 테스트 플래그 미지정 시 빈 토큰 기동 거부)와 상수 시간 비교(`subtle::ConstantTimeEq` 또는 바이트 동일 길이 XOR 폴딩)로 `/healthz` 외 모든 `/api/v1/*` 엔드포인트를 보호한다.
   - **엔드포인트 확장**:
     - `GET /healthz` (비인증 프로브)
     - `POST /api/v1/discover` (소스 하이퍼바이저 인벤토리 스캔)
     - `POST /api/v1/migrations` (비동기 잡 생성 및 `Inventory -> BaseCopy -> DeltaSync` 실행 착수)
     - `GET /api/v1/migrations` / `GET /api/v1/migrations/:id` (실시간 `LiveStreamProgress` 바이트 합산 뷰 반환)
     - `POST /api/v1/migrations/:id/cutover` (`CutoverQuiesce -> VirtIOInject -> CDI Upload` 실행 및 완료 시 `ready_for_boot` 체크포인트 반환)
     - `POST /api/v1/migrations/:id/mark-booted` (`ark-control-plane`이 `state.git` VM 커밋 직후 `CutoverBoot` / `Completed` 또는 `Failed` 체크포인트 확정)
     - `POST /api/v1/migrations/:id/rollback` (`source_vm_untouched == true` 검증, 스크래치 파일 삭제, 퀴에스된 소스 VM 재기동 신호 후 `RolledBack` 기록)
2. **SSRF · IP 피닝 · TLS 검증기 (`crates/providers/src/ssrf.rs`)**:
   - 기본 `https://` 강제, HTTP 리다이렉트 전면 금지(`reqwest::redirect::Policy::none()`).
   - DNS 해석 후 연결 IP를 고정(`reqwest::ClientBuilder::resolve_to_addrs`)하고 다음 대역을 무조건 차단: 루프백(`127.0.0.0/8`, `::1`), 링크로컬/메타데이터(`169.254.0.0/16`, `fe80::/10`), 멀티캐스트(`224.0.0.0/4`, `ff00::/8`), 미지정(`0.0.0.0/8`, `::`), K8s Pod(`10.244.0.0/16`), K8s Service(`10.96.0.0/12`), Talos CGNAT(`100.64.0.0/16`), 그리고 클러스터 노드 IP 목록(`ARK_CLUSTER_NODE_IPS`).
   - 사설망(`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`) 하이퍼바이저(예: Proxmox 호스트)는 **플러그인 설정 `allowPrivateLan: true`와 요청 `allow_private_lan: true`가 모두 켜져 있고 선택적 `allowedCidrs` 화이트리스트에 포함될 때만** 허용한다(`SsrfAndPrivateLanPolicySafety`).
   - TLS 검증: 시스템 루트 CA, 사용자 지정 `ca_pem`, 또는 자체 서명 Proxmox 노드를 위한 명시적 인증서 지문 피닝(`tls_fingerprint_sha256` SHA-256 일치 검증)만 허용한다(무검증 `danger_accept_invalid_certs(true)` 단독 사용 금지).
3. **실제 Proxmox VE `/api2/json` 클라이언트 (`crates/providers/src/proxmox_client.rs`)**:
   - 인증 헤더: `Authorization: PVEAPIToken=<token_id>=<token_secret>` (메모리 전용 `ZeroizeOnDrop` 래퍼 보관; 로그·에러 문자열·체크포인트 JSON 직렬화 `#[serde(skip)]` 철저 제외 `ZeroSecretsInCheckpoints`).
   - 호출 API:
     - `GET /api2/json/cluster/resources?type=vm`: 클러스터 QEMU VM 목록 수집.
     - `GET /api2/json/nodes/{node}/qemu/{vmid}/config` & `.../status/current`: 기존 `parse_proxmox_vm_config`와 결합해 vCPU, RAM, UEFI(`bios: ovmf`), 디스크 용량·스토리지, NIC MAC·브리지·VLAN 태그 추출.
     - `POST /api2/json/nodes/{node}/qemu/{vmid}/status/shutdown`: `CutoverQuiesce` 단계에서만 호출하여 게스트 ACPI/QGA 정상 종료 후 `status == "stopped"` 도달을 폴링 확인(소스 디스크/설정 삭제·변경 API는 코드에 아예 구현하지 않음!).
     - `POST /api2/json/nodes/{node}/qemu/{vmid}/status/start`: `CutoverQuiesce` 또는 `VirtIOInject` 단계에서 사전 컷오버 롤백(`RollbackMigration`)이 요청된 경우에만 무손실 소스 VM을 재기동.
4. **Fixed Newstyle TCP NBD Pull 클라이언트 & QEMU `drive-mirror` Push 리시버 (`crates/nbd-streamer/src/nbd_tcp.rs`)**:
   - **`TcpNbdBlockSource` (Pull 모드, `BlockSource` 트레이트 구현)**:
     - Fixed Newstyle 핸드셰이크(`INIT_PASSWD` `0x4e42444d41474943` + `IHAVEOPT` `0x49484156454f5054` 검증 → 클라이언트 플래그 `NBD_FLAG_C_FIXED_NEWSTYLE | NBD_FLAG_C_NO_ZEROES` 전송 → `NBD_OPT_GO` (`7`) 전송 및 `NBD_REP_INFO`에서 64비트 익스포트 크기 협상) 수행 후, 기존 `NbdRequestFrame`(`NBD_CMD_READ`, `NBD_CMD_DISC`, 최대 프레임 `4 MiB`)으로 `ChunkedStreamer`에 블록을 공급한다.
   - **`TcpNbdPushServer` (QEMU `drive-mirror` Push 수신 모드)**:
     - 잡 전용 128비트 난수 익스포트 이름(`mig-<job>-<random32hex>`)과 소스 하이퍼바이저 IP 화이트리스트 검증을 걸어 리스닝하고, Fixed Newstyle 서버 핸드셰이크 후 `NBD_CMD_WRITE`, `NBD_CMD_WRITE_ZEROES`, `NBD_CMD_FLUSH`, `NBD_CMD_TRIM`, `NBD_CMD_DISC` 프레임을 스크래치 `FileBlockBackend`에 기록한다.
5. **스트리밍 CDI 업로드 클라이언트 (`crates/nbd-streamer/src/cdi_upload.rs`) 및 비동기 잡 실행기**:
   - `CutoverQuiesce` 완료 후 스크래치 이미지에 대해 `virt-v2v-in-place`(`LIBGUESTFS_BACKEND=direct`, `/dev/kvm` 부재 시 `LIBGUESTFS_BACKEND_SETTINGS=force_tcg` 자동 폴백; 이미 VirtIO 드라이버를 가진 Linux 게스트나 `skip_virtio_inject=true` 시 생략)를 실행하고 스트리밍 SHA-256을 계산한다.
   - `ark-control-plane`이 발급해 준 단발성 `cdi_upload_token`과 `cdi-uploadproxy-signer-bundle` CA PEM으로 `POST https://cdi-uploadproxy.cdi.svc:443/v1beta1/upload`에 `ReaderStream`(`64 KiB` 버퍼, 전체 디스크 메모리 적재 `0`건)으로 스트리밍 업로드한다.
   - 매 상태 전이마다 기존 `CheckpointStore::save`(임시 파일 + `sync_all()` + 원자적 `rename`)로 단조 증가 `checkpoint_version`을 기록한다(`CheckpointMonotonicity`).

### 6.2 `ark-plugins/warm-migrator/` 차트 패키징 & `ark-control-plane` 원자적 VM 컷오버 (`pkg/migration/`)

1. **`ark-plugins/warm-migrator/plugin.yaml` 및 `charts/warm-migrator` (`0.2.0`)**:
   - `metadata.id: warm-migrator`, `version: 0.2.0`, `requiredCapabilities: ["kubevirt-read", "kubevirt-write", "kubeovn-read", "csi-read", "warm-migration", "cdi-upload"]`.
   - `spec.secrets`: `MIGRATOR_AUTH_TOKEN`(`autoGenerate: true`), `PVE_API_TOKEN_ID`, `PVE_API_TOKEN_SECRET`, `VCENTER_USERNAME`, `VCENTER_PASSWORD`.
   - `uiHooks.sidebarMenu`: `{id: "warm-migration", label: "Warm Migration", icon: "arrow-right-left", routePath: "/extensions/warm-migration", order: 70}`.
   - 차트 리소스(`namespace: ark-plugins`, `PSA: baseline` 100% 준수):
     - `ServiceAccount`(`automountServiceAccountToken: false`, RBAC 바인딩 `0`개)
     - `PersistentVolumeClaim/warm-migrator-data`(기본 `20Gi`, `values.yaml`에서 조정 가능)
     - `Deployment/warm-migrator`(`UID 65532` 또는 비특권 사용자, `allowPrivilegeEscalation: false`, `capabilities.drop: ["ALL"]`, `devices.kubevirt.io/kvm` 요청 없음, `/var/lib/ark-migrator/{checkpoints,scratch}` 마운트)
     - `Service/warm-migrator`(`ClusterIP`, `:8090`)
     - `NetworkPolicy/warm-migrator-control-plane-only`(`ark-system`의 `app: ark-control-plane` TCP `8090` 단독 허용; 선택적 `nbdPush.enabled=true`일 때만 지정된 하이퍼바이저 CIDR에서 NBD 수신 포트 인그레스 추가 허용)
2. **`ark-control-plane` `pkg/migration/manager.go` — MAC/IP 충돌 펜스 및 원자적 `state.git` VM 컷오버**:
   ```mermaid
   sequenceDiagram
       participant UI as ark-web-console
       participant CP as ark-control-plane
       participant MIG as warm-migrator (Rust)
       participant PVE as Proxmox VE
       participant CDI as cdi-uploadproxy (ark-images)
       participant GIT as state.git -> Flux

       UI->>CP: StartMigration(vmid, nic_mappings[MAC, IP, subnet], pool)
       CP->>CP: 1. Stage 1 MAC/IP 예약 펜스 선점 (identityFence[MAC,IP] = jobId)
       CP->>CDI: 2. 스테이징 DataVolume/ark-images/mig-<id>-disk-0 (source.upload) 생성
       CP->>MIG: 3. POST /api/v1/migrations (Bearer auth)
       MIG->>PVE: 4. Inventory -> BaseCopy -> DeltaSync (소스 VM 무중단 Running 유지!)
       UI->>CP: AdvanceMigrationCutover(jobId)
       CP->>CDI: 5. 단발성 UploadTokenRequest 발급
       CP->>MIG: 6. POST /api/v1/migrations/:id/cutover (ephemeral upload token + CA)
       MIG->>PVE: 7. CutoverQuiesce (ACPI 정상 종료 확인 + 최종 더티 블록 동기화)
       MIG->>MIG: 8. VirtIOInject + SHA-256 계산
       MIG->>CDI: 9. HTTPS 스트리밍 업로드 완료 -> DataVolume/DataSource Succeeded
       CP->>GIT: 10. Lease 아래 동일 MAC/IP/vCPU/RAM/서브넷/풀 KubeVirt VM 원자 커밋 & 펜스 인계
       CP->>MIG: 11. POST /api/v1/migrations/:id/mark-booted (CutoverBoot -> Completed)
   ```
   - **사전 컷오버 롤백 (`RollbackMigration`)**: `CutoverBoot` 커밋 전(`source_vm_untouched == true`)에는 (1) `ark-images`의 스테이징 `DataVolume`/`DataSource`/`PVC`를 UID 조건부 삭제하여 `NotFound`까지 확인(`OrphanDataVolumeCleanupOnAbort`) → (2) `warm-migrator` `/rollback` 호출(소스 VM이 `CutoverQuiesce`로 멈춰 있었다면 Proxmox `/status/start` 재기동) → (3) 컨트롤 플레인 MAC/IP 예약 펜스 해제의 엄격한 순서로 실행한다.
   - **사후 컷오버 롤백 금지 (`RollbackOnlyWhenSourceUntouched`)**: `state.git`에 타겟 VM이 커밋된(`CutoverBoot`) 이후에는 `FAILED_PRECONDITION: MIGRATION_ROLLBACK_UNSAFE_POST_CUTOVER`로 자동 롤백을 거부하여 두 하이퍼바이저에서 동일 MAC/IP VM이 동시에 살아나는 스플릿 브레인을 원천 봉쇄한다.

---

## 7. 전 트랙 최소 권한 RBAC 및 `NetworkPolicy` 보안 매트릭스

| 주체 (`ServiceAccount`) | 네임스페이스 / 바인딩 | 허용 리소스 및 Verbs (`*` 와일드카드 `0`건) | 네트워크 격리 (`NetworkPolicy`) |
| :--- | :--- | :--- | :--- |
| `SA/ark-system/ark-control-plane` | `Role/ark-plugins/ark-plugins-manager` | `secrets`: CRUD (`ark-plugins` 한정)<br>`helmreleases`: `get, list, watch, patch, delete`<br>`pods, services, arkfunctions`: `get, list, watch` | 아웃바운드 → `ark-plugins` `:8090..8093` Bearer 인증 호출 |
| `SA/ark-system/ark-control-plane` | `Role/flux-system/ark-flux-kustomization-reader` | `kustomizations` `patch`: `resourceNames: ["ark-tenants", "ark-storage-infra", "ark-storage-clusters", "ark-plugins"]` | 기존 Flux 내부 웹훅/패치 경로 |
| `SA/ark-plugins/ext-dns-dhcp` | **RBAC 바인딩 `0`개** (`automountServiceAccountToken: false`) | 쿠버네티스 API 권한 `0` | 인그레스: `ark-system/ark-control-plane` → TCP `8091` 단독 허용 |
| `SA/ark-plugins/ai-jev-mcp` | **RBAC 바인딩 `0`개** (`automountServiceAccountToken: false`) | 쿠버네티스 API 권한 `0` | 인그레스: `ark-system/ark-control-plane` → TCP `8093` 단독 허용 |
| `SA/ark-plugins/faas-kata` | `Role/ark-plugins/faas-kata-manager` + 읽기 전용 `ClusterRole/faas-kata-runtimeclass-reader` | `ark-plugins` 내 `arkfunctions, deployments, deployments/scale, services` CRUD, `pods, endpoints, endpointslices` 읽기; 전역 `runtimeclasses` 읽기 전용 | 액티베이터(`:8092`): `ark-control-plane` 단독 허용<br>함수 파드(`:8080`): `faas-kata` 액티베이터 단독 허용 |
| `SA/ark-plugins/warm-migrator` | **RBAC 바인딩 `0`개** (`automountServiceAccountToken: false`) | 쿠버네티스 API 권한 `0` *(단발성 CDI 업로드 토큰만 수신)* | 인그레스: `ark-system/ark-control-plane` → TCP `8090` 단독 허용 |

---

## 8. Go / Rust 구현체 `everystate conform` NDJSON 트레이스 스키마 규격

모든 `conform` 트레이스는 첫 줄에 초기 상태 `{"state": {...}}`를 기록하고, 이후 매 원자적 전이마다 `{"action": "<ActionName>", "params": [...], "state": {...}}`(파라미터가 없는 액션은 `"params"` 생략) 한 줄씩 기록하는 표준 `everystate@0.4.6` NDJSON 규격을 따른다.

### 8.1 `PluginLifecycle.tla` 트레이스 스키마 (Go `ark-control-plane/pkg/plugins/plugin_lifecycle_conform_test.go`)

- **상태 객체 (`state`) 전체 필드 (22개 키)**:
  - `cpOnline`: `bool`
  - `leaseHolder`: `"None" | "op1" | "op2"`, `leaseOp`: `"None" | "Enable" | "Disable"`, `leasePlugin`: `"None" | "ext-dns-dhcp" | "ai-jev-mcp"`
  - `preCommitLiveMutated`: `bool` (항상 `false`), `orphanCleanedWhileInvalid`: `bool` (항상 `false`)
  - `gitHeadRev`: `0..4`, `fluxGitRev`: `0..4`, `ksAppliedRev`: `0..4`, `ksReconciling`: `bool`
  - `gitTreeAtRev`: `{"r0".."r4": {"ai-jev-mcp": bool, "ext-dns-dhcp": bool}}`
  - `gitLastEnableRev`, `gitLastDeleteRev`: `{"ai-jev-mcp": 0..4, "ext-dns-dhcp": 0..4}`
  - `gitSecretNonce`, `k8sSecretGen`: `{"ai-jev-mcp": 0..2, "ext-dns-dhcp": 0..2}`
  - `gitHasPlaintextSecret`: `{"ai-jev-mcp": false, "ext-dns-dhcp": false}`, `rpcExposedSecretValue`: `false`
  - `liveHelmState`: `{"ai-jev-mcp"|"ext-dns-dhcp": "Absent"|"Installing"|"Ready"|"Degraded"|"SuspendedOrphan"|"Uninstalling"}`
  - `pluginCacheStatus`: `{"ai-jev-mcp"|"ext-dns-dhcp": "Available"|"Reconciling"|"Active"|"Degraded"|"Disabled"}`
  - `legacyJevReady`: `bool`, `everHarnessJevActive`: `bool`, `jevActiveRoute`: `"Deterministic" | "Legacy" | "Harness"`
- **액션 시그니처**: `UpsertPluginSecret(p)`, `AdoptLegacyJevSecret`, `AcquireEnableLease(a, p)`, `CommitEnableOrConfigure(a, p)`, `AcquireDisableLease(a, p)`, `CommitDisablePlugin(a, p)`, `AbortLease(a)`, `FluxFetchGit(r)`, `FluxBeginReconcile`, `FluxFinishReconcile(orphanMode)`, `HelmInstallReady(p)`, `HelmInstallDegraded(p)`, `CleanupOrphanedHelmRelease(p)`, `HelmFinishUninstall(p)`, `RetireLegacyJev`, `CrashControlPlane`, `RecoverControlPlane`.

### 8.2 `WarmMigration.tla` 트레이스 스키마 (Rust `crates/migrator-core/tests/conform_trace_tests.rs` & Go `pkg/migration/warm_migration_conform_test.go`)

- **상태 객체 (`state`) 전체 필드 (18개 키)**:
  - `allowPrivateLan`: `bool`, `migratorOnline`: `bool`
  - `nativeGitVmPresent`: `{"id1": bool, "id2": bool}`, `identityFence`: `{"id1"|"id2": "None"|"m1"|"m2"}`
  - `phase`: `{"m1"|"m2": "Absent"|"Inventory"|"BaseCopy"|"DeltaSync"|"CutoverQuiesce"|"VirtIOInject"|"CutoverBoot"|"Completed"|"RolledBack"|"Failed"}`
  - `jobIdentity`: `{"m1"|"m2": "None"|"id1"|"id2"}`, `jobEndpointClass`: `{"m1"|"m2": "None"|"PublicOrPinnedHTTPS"|"PrivateLAN"|"MetadataOrClusterInternal"}`
  - `visitedPhases`: `{"m1"|"m2": string[]}` (TLA+ 집합 → 정렬된 문자열 배열)
  - `deltaPasses`: `{"m1"|"m2": 0..1}`, `checkpointVer`: `{"m1"|"m2": 0..8}`
  - `sourceVmRunning`, `sourceConfigDisksMutated`, `sourceVmUntouched`, `gitVmCommitted`, `targetVmActive`, `checkpointRegressed`, `checkpointHasSecret`: `{"m1": bool, "m2": bool}`
  - `targetDvState`: `{"m1"|"m2": "Absent"|"Uploading"|"Ready"}`
- **액션 시그니처**: `CreateNativeGitOpsVm(id)`, `DeleteNativeGitOpsVm(id)`, `StartMigration(j, id, epClass)`, `BeginBaseCopy(j)`, `EnterDeltaSync(j)`, `IterateDeltaSync(j)`, `QuiesceSourceForCutover(j)`, `RunVirtIOInjectAndFinalizeDv(j)`, `CommitAndBootCutoverVm(j)`, `CompleteMigration(j)`, `FailPreCutover(j)`, `FailPostCutoverBoot(j)`, `CleanupOrphanDataVolume(j)`, `RollbackPreCutoverMigration(j)`, `CrashMigrator`, `RecoverMigrator`.

### 8.3 `FaasScaleToZero.tla` 트레이스 스키마 (Go `ark-plugins/faas-kata/pkg/scaler/faas_conform_test.go`)

- **상태 객체 (`state`) 전체 필드 (15개 키)**:
  - `activatorOnline`: `bool`, `fnRegistered`: `bool`
  - `runtimeClassName`: `"None" | "kata" | "kata-clh" | "kata-qemu"`, `resolvedHandler`: `"None" | "kata" | "kata-clh" | "kata-qemu"`
  - `replicas`: `0..1`, `k8sDesiredReplicas`: `0..1`, `k8sPodState`: `"Stopped" | "Pending" | "PodReady" | "SandboxFailed"`, `k8sEndpointReady`: `bool`
  - `starting`: `bool`, `stopping`: `bool`, `idleEligible`: `bool`
  - `activeCount`: `0..2`, `epochScaleUpCount`: `0..2`, `totalColdStarts`: `0..4`
  - `callerState`: `{"c1"|"c2"|"c3": "Idle"|"WaitingStart"|"WaitingStop"|"Executing"|"RejectedLimit"|"FailedStart"}`
- **액션 시그니처**: `RegisterFunction(rc)`, `DeleteFunction`, `InitiateColdStart(c)`, `CoalesceOnColdStart(c)`, `CancelWaitingStartCaller(c)`, `K8sPodBecomesReady`, `PublishReadyEndpoint`, `K8sPodSandboxFail`, `K8sPodStartTimeoutOrFail`, `AcquireWarmSlot(c)`, `RejectAtMaxConcurrency(c)`, `FinishExecution(c)`, `ResetTerminalCaller(c)`, `AdvanceIdleTimer`, `BeginIdleSweep`, `WaitOnInFlightStop(c)`, `CompleteIdleSweep`, `FailIdleSweep`, `CrashActivator`, `RehydrateActivatorFromK8s`.

---

## 9. `everystate@0.4.6` TLA+ 정형 검증 결과 및 저장소별 빌드·PR 실행 순서

### 9.1 3종 TLA+ 전수 모델 검증 요약표 (전체 Exit `0` · 골든 `conform` 10종 Exit `0` · 음성 변이 `25 / 25` Exit `12`)

| 명세 파일 | 불변식 수 | 생성 상태 수 (Generated) | 고유 상태 수 (Distinct) | 탐색 깊이 (Depth) | 소요 시간 | 종료 코드 | 골든 `conform` 트레이스 | 음성 변이 검출 |
| :--- | :---: | ---: | ---: | :---: | :---: | :---: | :--- | :---: |
| **[PluginLifecycle.tla](../specs/tla/PluginLifecycle.tla)** ([.cfg](../specs/tla/PluginLifecycle.cfg)) | **11개** | `560,736` | **`121,430`** | `28` | `< 1s` | **`0` (PASS)** | `3`종 전체 Exit `0` (`23, 26, 17` obs) | **`8 / 8` Exit `12`** (`PMUT-1..8`) |
| **[WarmMigration.tla](../specs/tla/WarmMigration.tla)** ([.cfg](../specs/tla/WarmMigration.cfg)) | **10개** | `462,674` | **`162,320`** | `22` | `< 1s` | **`0` (PASS)** | `4`종 전체 Exit `0` (`9, 10, 14, 8` obs) | **`9 / 9` Exit `12`** (`WMUT-1..9`) |
| **[FaasScaleToZero.tla](../specs/tla/FaasScaleToZero.tla)** ([.cfg](../specs/tla/FaasScaleToZero.cfg)) | **7개** | `19,176` | **`3,317`** | `24` | `< 1s` | **`0` (PASS)** | `3`종 전체 Exit `0` (`16, 22, 17` obs) | **`8 / 8` Exit `12`** (`FMUT-1..8`) |
| **합계** | **28개** | **`1,042,586`** | **`287,067`** | — | `< 2s` | **`0` (ALL PASS)** | **`10`종 (`162` obs) Exit `0`** | **`25 / 25` Exit `12`** |

### 9.2 음성 변이(Negative Mutation) 25종 검출 매트릭스

| 변이 ID | 대상 명세 | 주입한 적대적 결함 / 레이스 시나리오 | 검출된 위반 불변식 | 종료 코드 |
| :--- | :--- | :--- | :--- | :---: |
| `PMUT-1` | `PluginLifecycle` | `DisablePlugin` 커밋 전 라이브 `HelmRelease` 선제 언인스톨 변이 후 커밋 중단 (`#82` 회귀) | `NeverPreCommitLiveHelmMutation` | **`12`** |
| `PMUT-2` | `PluginLifecycle` | 빠른 `Disable(r2) -> Enable(r3)` 토글 경합 중 `gitHeadRev` 재확인 없이 고아 `HelmRelease` 삭제 | `OrphanUninstallRequiresFluxConvergence` | **`12`** |
| `PMUT-3` | `PluginLifecycle` | `Enable(r1)->Disable(r2)->Enable(r3)->Disable(r4)`에서 과거 `ksAppliedRev=2` 수렴만으로 `r4` 삭제 전 조기 정리 | `OrphanUninstallRequiresFluxConvergence` | **`12`** |
| `PMUT-4` | `PluginLifecycle` | 플러그인 활성화 시 `state.git` 매니페스트에 평문 시크릿 포함 커밋 | `ZeroPlaintextSecretsInGitAndRpc` | **`12`** |
| `PMUT-5` | `PluginLifecycle` | Flux `HelmRelease`가 `Ready`에 도달하기 전 `EnablePlugin` 즉시 `ACTIVE` 상태 기록 | `ActiveStatusRequiresReadyHelmAndGitDesired` | **`12`** |
| `PMUT-6` | `PluginLifecycle` | `ark-plugins` 내 K8s `Secret` 준비 없이 `HelmRelease` 활성화 커밋 허용 | `EnabledPluginRequiresConfiguredSecret` | **`12`** |
| `PMUT-7` | `PluginLifecycle` | `ark-plugins/ai-jev-mcp` 파드가 `Ready`가 되기 전(`Installing`) `jevbridge.Router`를 `Harness`로 조기 전환 | `JevRouteConsistency` | **`12`** |
| `PMUT-8` | `PluginLifecycle` | 하네스 관리 `ai-jev-mcp`가 `Harness` 활성 상태에 도달하기 전 레거시 VM `2072` `ai-jev-mcp` 조기 퇴역 | `LegacyJevNeverRetiredBeforeHarnessActive` | **`12`** |
| `WMUT-1` | `WarmMigration` | 사전 컷오버(`BaseCopy`) 단계에서 소스 VM을 조기 중지 | `SourceVmUntouchedPreCutover` | **`12`** |
| `WMUT-2` | `WarmMigration` | 소스 VM 종료 확인(`CutoverQuiesce`) 전에 타겟 VM을 부팅하여 동일 MAC/IP 스플릿 브레인 유발 | `NoSplitBrainActiveVm` | **`12`** |
| `WMUT-3` | `WarmMigration` | `CutoverBoot` 진입 후 부팅 실패 상태에서 이미 `sourceVmUntouched=false`인 잡에 자동 롤백 허용 | `RollbackOnlyWhenSourceUntouched` | **`12`** |
| `WMUT-4` | `WarmMigration` | `ark-migrator` 파드 재시작 복구 시 `checkpoint_version`이 `0`으로 역행 | `CheckpointMonotonicity` | **`12`** |
| `WMUT-5` | `WarmMigration` | 사전 컷오버 중단/롤백 시 `ark-images` 스테이징 `DataVolume` 미삭제 상태로 `RolledBack` 완료 | `OrphanDataVolumeCleanupOnAbort` | **`12`** |
| `WMUT-6` | `WarmMigration` | `DeltaSync` 단계를 건너뛰고 `BaseCopy`에서 곧바로 컷오버 진입 허용 | `CutoverPrerequisitesEnforced` | **`12`** |
| `WMUT-7` | `WarmMigration` | 이관 중 예약된 `(MAC, StaticIP)` 펜스를 무시하고 네이티브 GitOps VM 생성 허용 | `MacIpConflictFenceSafety` | **`12`** |
| `WMUT-8` | `WarmMigration` | SSRF 가드가 클라우드 메타데이터/클러스터 내부 대역 또는 미승인 사설 LAN 엔드포인트 허용 | `SsrfAndPrivateLanPolicySafety` | **`12`** |
| `WMUT-9` | `WarmMigration` | `PVEAPIToken` 시크릿을 디스크 체크포인트 JSON에 직렬화 저장 | `ZeroSecretsInCheckpoints` | **`12`** |
| `FMUT-1` | `FaasScaleToZero` | `0 -> 1` 콜드스타트 중 도착한 동시 요청이 합류 대신 중복 K8s `Deployment` 스케일업 발행 | `ColdStartCoalescingSingleScaleUp` | **`12`** |
| `FMUT-2` | `FaasScaleToZero` | `MaxConcurrency` 상한을 초과하여 슬롯 할당 허용 | `MaxConcurrencyEnforced` | **`12`** |
| `FMUT-3` | `FaasScaleToZero` | `PodReady` 직후 `EndpointSlice` 준비 완료 전에 요청을 프록시하여 `502` 유발 | `ActiveExecutionRequiresReadyMicroVm` | **`12`** |
| `FMUT-4` | `FaasScaleToZero` | `activeCount > 0` 실행 중 요청이 남아 있는 상태에서 유휴 `1 -> 0` 스윕 강행 | `NeverSweepWhileActiveOrStarting` | **`12`** |
| `FMUT-5` | `FaasScaleToZero` | 콜드스타트 직후 깨어난 합류 대기자(`WaitingStart`)가 슬롯을 잡기 전 `SweepIdle`이 파드를 회수 | `NeverSweepWhileActiveOrStarting` | **`12`** |
| `FMUT-6` | `FaasScaleToZero` | 콜드스타트 타임아웃/샌드박스 실패 시 K8s `Deployment`를 `replicas=0`으로 되돌리지 않아 MicroVM 누수 | `NoOrphanMicroVmOnFailureOrZero` | **`12`** |
| `FMUT-7` | `FaasScaleToZero` | 콜드스타트를 시작한 첫 호출자의 HTTP 취소로 `starting`만 끊기고 K8s `Deployment` `replicas=1`이 고아로 잔류 | `NoOrphanMicroVmOnFailureOrZero` | **`12`** |
| `FMUT-8` | `FaasScaleToZero` | Talos `v1.9.5`에서 `RuntimeClass/kata-clh`를 미존재 containerd 핸들러 `kata-clh`로 매핑 | `TalosV195KataHandlerCompatibility` | **`12`** |

### 9.3 재현 명령어

```bash
export PATH=/var/lib/openbot/OpenBot/Agents/agent-cdf9926a-7449-4d8e-b82d-d82e47e7e42d/.tools/bin:/var/lib/openbot/.config/OpenBot/provider-runtimes/bun/linux-x64/1.4.5/bin:$PATH
cd /var/lib/openbot/OpenBot/Shared/ark-design/phase7-arch

everystate -workers auto -config PluginLifecycle.cfg PluginLifecycle.tla
everystate -workers auto -config WarmMigration.cfg WarmMigration.tla
everystate -workers auto -config FaasScaleToZero.cfg FaasScaleToZero.tla

node checks/plugin_lifecycle.mjs .
node checks/warm_migration.mjs .
node checks/faas_scale_to_zero.mjs .
```

### 9.4 저장소별 권장 빌드 & PR 실행 순서 (`1 Task = 1 PR`, DBaaS 제외)

1. **PR 1 — `ark-planning`**: `docs/phase7-plugins-design.md`, `specs/tla/{PluginLifecycle,WarmMigration,FaasScaleToZero}.{tla,cfg}`, `specs/tla/traces/{plugin_01..03,migration_01..04,faas_01..03}.ndjson`, `scripts/tla/checks/{plugin_lifecycle,warm_migration,faas_scale_to_zero}.mjs`, `specs/tla/manifest.json` 등록 및 CI 게이트 통과.
2. **PR 2 — `ark-proto` (`v0.5.0`)**: `common.proto`(`ActionType` `30..39`), `plugin.proto`(런타임 상태·시크릿 키 인디케이터 및 `PluginConfigService`·`DnsDhcpService`·`FaasService`), `migration.proto`(`MigrationService`), `schemas/plugin-manifest.schema.json` 반영, Go/TS 바인딩 재생성 및 `v0.5.0` 릴리스(`ark-control-plane` `v0.4.6` `main` 무수정 호환).
3. **PR 3 — `ark-migrator` (`v0.2.0`)**: Bearer 인증, SSRF/IP 피닝/TLS 검증기(`allow_private_lan` 옵트인), Proxmox VE `/api2/json` `PVEAPIToken` 클라이언트, Fixed Newstyle TCP NBD Pull/Push 스트리머, `cdi-uploadproxy` 스트리밍 업로더, 비동기 잡 실행기 & Rust `WarmMigration` `conform` 테스트 및 GHCR `v0.2.0` 이미지 발행.
4. **PR 4 — `ark-plugins` (`v0.4.0`)**: `ext-dns-dhcp`(`1.5.0` Bearer/NetPol/`status`/`preview`/`sync`/RBAC `0`개), `ai-jev-mcp`(`0.7.0` 비루트 하드닝/메모리 예산), `faas-kata`(`1.0.0` 인클러스터 `KubernetesBackend`, 네임스페이스 `Role`, 분리 콜드스타트 컨텍스트/`EndpointSlice`/`0` 롤백, Talos `v1.9.5` `RuntimeClass -> handler: kata`, Go `FaasScaleToZero` `conform` 테스트), `warm-migrator`(`0.2.0` 신규 차트 & `plugin.yaml`), GHCR 이미지 및 `oci://ghcr.io/ark-cloud-repo/charts` OCI 차트 4종 발행.
5. **PR 5 — `ark-control-plane` (`v0.5.0`, 트랙별 분할 PR 가능)**:
   - P7-A: 내장 `go:embed` 카탈로그, `plugins/<id>/helmrelease.yaml` Lease 커밋, 난수 논스 쓰기 전용 K8s `Secret`, `#83`/`#84` Flux 수렴 고아 `HelmRelease` 정리, `ClusterSyncer` `ark-plugins` 감시 & `WatchPlugins`, `PluginConfigService`, Go `PluginLifecycle` `conform` 테스트.
   - P7-B/C/D: `DnsDhcpService` 서브넷 임대 브리지, 동적 `jevbridge.Router`, `FaasService` 프록시, `MigrationService`(MAC/IP 펜스, 단발성 CDI 토큰, 원자 GitOps VM 컷오버, Go `WarmMigration` `conform` 테스트).
6. **PR 6 — `ark-os-image` (`v0.5.0`)**: `Namespace/ark-plugins`(`PSA: baseline`, `prune: disabled`), `HelmRepository/ark-official-plugins`, `Kustomization/ark-plugins`, `Receiver/ark-tenant-webhook` `plugins/` 확장, `Role/ark-plugins/ark-plugins-manager`, `imager/{schematic,talos-profile}.yaml` `siderolabs/kata-containers` 추가, `ark-control-plane:v0.5.0` 다이제스트 핀 및 `pkg/dagverify` 통과.
7. **PR 7 — `ark-web-console` (`v0.5.0`) & VM `2072` 라이브 E2E 검증**:
   - `[EXTENSIONS]` 실시간 상태·파드 수·쓰기 전용 시크릿 설정 드로어, `DNS & DHCP` 미리보기/동기화 탭, `Kata FaaS` 함수 CRUD/호출 뷰, `Warm Migration` 탐색·델타 진행률·컷오버·롤백 뷰 구현(Zero-Green 토큰 엄수, DBaaS UI 미포함).
   - 격리 랩 VM `2072`(`https://192.168.200.72:30443`) 최신 배포, `GEMINI_API_KEY` 무유출 `ark-plugins/ai-jev-mcp` 이관 및 레거시 파드 퇴역, 플러그인 원클릭 활성화/비활성화 및 실기능 E2E 검증.

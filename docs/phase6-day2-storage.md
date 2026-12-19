# Ark Cloud OS Phase 6 (`v0.4.0`) 아키텍처 및 계약 명세서 — Part B: Day-2 스토리지 관리 (Stage 1 외부·기본 풀·승인 펜스 드레인 & Stage 2 HCI 디스크 확장)

- **문서 경로**: `docs/phase6-day2-storage.md`
- **계약 기준 커밋 (`ark-proto#2` `main` 머지 동결)**: `713f48c` (PR r2 `d8da3ee`, `proto/ark/v1/{common,storage,storage_admin}.proto` — `.proto` 무수정 동결)
- **정형 검증 아티팩트**:
  - [StorageDay2.tla](../specs/tla/StorageDay2.tla) / [StorageDay2.cfg](../specs/tla/StorageDay2.cfg)
  - 샘플 `conform` 트레이스 7종: [storage_01_stage1_nfs_default_switch_and_resync.ndjson](../specs/tla/traces/storage_01_stage1_nfs_default_switch_and_resync.ndjson), [storage_02_hci_longhorn_and_single_node_ceph.ndjson](../specs/tla/traces/storage_02_hci_longhorn_and_single_node_ceph.ndjson), [storage_03_ha_auto_talos_and_ceph_rep3.ndjson](../specs/tla/traces/storage_03_ha_auto_talos_and_ceph_rep3.ndjson), [storage_04_drain_pending_pvc_race_abort_and_tombstone.ndjson](../specs/tla/traces/storage_04_drain_pending_pvc_race_abort_and_tombstone.ndjson), [storage_05_same_slot_same_size_swap_blocks_wipe.ndjson](../specs/tla/traces/storage_05_same_slot_same_size_swap_blocks_wipe.ndjson), [storage_06_create_pool_prefence_orphan_abort_and_live_sc_release.ndjson](../specs/tla/traces/storage_06_create_pool_prefence_orphan_abort_and_live_sc_release.ndjson), [storage_07_drain_prefence_inflight_persist_abort_and_quiesced_tombstone.ndjson](../specs/tla/traces/storage_07_drain_prefence_inflight_persist_abort_and_quiesced_tombstone.ndjson)
  - 고정 음성 변이(`17`종) 및 트레이스 불변식 검증기: [storage_day2.mjs](../scripts/tla/checks/storage_day2.mjs)
- **분할 범위 안내**: 내부 이미지 저장소(OpenStack Glance 스타일 카탈로그, 청크 스트리밍 업로드, 고정 IP URL 인제스트, 불변 버전 `cloudInitNoCloud` Secret) 및 라이브 VM `Provisioning` 고착 수정 명세와 `ImageLifecycle.tla`는 3라운드 분할 규칙에 따라 Part A([phase6-glance-image-repo.md](./phase6-glance-image-repo.md))에서 독립 관리한다. 본 문서(Part B)는 Day-2 스토리지 Stage 1 및 Stage 2 HCI 범위만 단독으로 다룬다.
- **작성자**: Keel Architect (`ark` 구조·계약·경계 설계 & `everystate@0.4.6` TLA+ 모델 검증)
- **기준 베이스라인 (`v0.3.2` on `origin/main`)**:
  - `ark-os-image` (`Talos v1.9.5`, `Kubernetes v1.32.3`, `Flux v2.5.1`, `Kube-OVN v1.13.15`, `KubeVirt v1.4.0`, `CDI v1.61.0`)
  - `ark-control-plane` (`v0.3.2`, `GOMEMLIMIT=48MiB` / Pod limit `64Mi`, `ClusterSyncer`, `GitEngine` + `FluxNotifier`)
  - `ark-proto` (`v0.3.2` 호환 `v0.4.0` 가산 계약, `buf lint` & `buf breaking` `FILE` 호환 필수)
  - `ark-web-console` (`v0.3.2`, nginx `:8443` reverse proxy + Zero-Green React/TS UI)
- **실클러스터 E2E 검증 타겟**: 격리 랩 VM `2072` (`ark-lab-01`, `https://192.168.200.72:30443`, `admin`/`admin`)

---

## 1. 핵심 요약 및 구조 설계 후보 비교 (`poteto-mode`)

**`state.git` 내부 2계층 스토리지 GitOps(`ark-storage-infra` `./storage/infra` → `ark-storage-clusters` `./storage/clusters`)와 모든 `kube-apiserver` 엔드포인트 개별 실측(`AllEnforced`) + 타이머 만료와 분리된 `create`+`patch`(Server-Side Apply) 통합 APF 및 2단계 분리 `/metrics` 조회(Pass 1: 전 서버 `executing == 0` 선확인 `ObserveFenceInFlightZero` → Pass 2: 별도 후속 조회로 `POST|PATCH|APPLY` 누적 오류·타임아웃 불변 및 `process_start_time_seconds` 연속성 재확인 `VerifyFenceQuiesced`)를 결합한 `ValidatingAdmissionPolicy` 사전 예약 생성·드레인·영구 툼스톤(`Tombstone`) 프로토콜, 그리고 K8s 쓰기 권한이 `0`개인 노드 격리형 디스크 프로브(`NodeDiskProbeService`) + 하드웨어 고유 식별자(`stable_id`: WWN/EUI/NGUID 또는 노드 내 비중복 하드웨어 시리얼 전용, `bus_path`/`by-path` 폴백 전면 금지) 기반 라이브 재검증을 통해 OS 재설치나 Flux 소유권 충돌, 외부 `Pending`/지연 저장 PVC 하이재킹, 동일 슬롯·동일 용량 핫스왑 오포맷 없이 Day-2 외부·HCI 스토리지 확장을 완결한다.**

### 1.1 경계 B — Stage 1 부트스트랩(`ark-stage-1-csi-git`) vs Day-2 스토리지 GitOps 소유권, 사전 펜스 기반 신규 풀 예약 생성, 타이머 분리형 인플라이트 해소 검증 드레인 & 영구 툼스톤

- **후보 B1 (채택: Stage 1 `IfNotPresent` 시드 + 2계층 `./storage/{infra,clusters}` + 명시적 `storageClassName` 고정 + 전 APIServer `ValidatingAdmissionPolicy` 실측·인플라이트 쓰기 해소 실측 기반 신규 풀 사전 예약 & 무강제 드레인 영구 툼스톤)**:
  - `ark-stage-1-csi-git`(`ark-bootstrap`, `prune: true`, `24h`)에는 부트스트랩 필수 배관(5개 CSI `Namespace` `privileged` PSA, 4개 `HelmRepository`, `local-path-provisioner` Deployment/RBAC, `PVC/ark-state-git`)만 남기고, `StorageClass/local-path`와 `ConfigMap/local-path-config` 두 리소스에만 **`kustomize.toolkit.fluxcd.io/ssa: IfNotPresent`** + **`kustomize.toolkit.fluxcd.io/prune: disabled`**를 부여한다. 4개 대기 `HelmRelease`는 전량 `state.git`으로 이관한다.
  - `state.git` 스토리지를 `ark-storage-infra`(`./storage/infra`: 내장 K8s/Flux 리소스 및 풀 삭제 영구 툼스톤 `ValidatingAdmissionPolicy`)와 `ark-storage-clusters`(`./storage/clusters`, `dependsOn: [ark-storage-infra]`: `CephCluster`·`CephBlockPool`·Longhorn 노드 디스크 CR)로 2계층 분리한다.
  - 기본 풀 전환(`SetDefaultStoragePool`) 시 `state.git`에서는 항상 단일 기본 풀(`GitExactlyOneDefaultPool`)을 유지하되, Flux `kustomize-controller`가 `StorageClass`를 객체별로 순차 적용하는 과도기에 라이브 기본 클래스가 일시적으로 `0`개 또는 `2`개일 수 있으므로 **모든 Ark 생성 PVC/DataVolume에 빈 `""` 대신 명시적 `spec.storageClassName`을 고정**(`NewArkPVCsAlwaysExplicitClass`)한다.
  - **승인 시점·타이머 만료·2단계 `/metrics` 저장 완료 판정의 분리, `PATCH`(SSA) 생성 경로 포괄 및 검증 가능 범위 게이트**: 단일 로드밸런스 `DryRun` 1회 호출만으로는 HA 다중 `kube-apiserver` 중 미반영 서버로의 지연 승인(`SMUT-14`)을 막을 수 없고, 전 서버 차단(`AllEnforced`) 이후에도 `--request-timeout`(+여유 시간) 대기가 끝났다는 이유만으로 인플라이트 쓰기가 끝났다고 가정할 수 없다(`SMUT-13a`, `SMUT-13b`, `SMUT-13c`). 나아가 Kubernetes `v1.32.3`에서 미존재 PVC에 대한 Server-Side Apply(`PATCH`, `application/apply-patch+yaml`)는 `requestinfo.go:123-170`에서 `verb="patch"`로 분류되어 `create` 전용 APF와 `POST` 전용 지표를 모두 우회한 채 `handlers/patch.go:580-652`의 생성 승인을 거쳐 저장될 수 있으며(`SMUT-15a`, `SMUT-15b`), `client_golang v1.19.1`의 `Registry.Gather()`(`registry.go:412-521`)는 메트릭 패밀리를 순차 수집하므로 단일 `/metrics` 응답 안에서 `오류 카운터 0 조회 → 인플라이트 요청 타임아웃(카운터 증가 + 실행 좌석 해제) → 실행 수 0 조회`가 섞여 두 값이 모두 `0`으로 읽히는 관측 찢김(Tearing)이 발생할 수 있다(`SMUT-16a`, `SMUT-16b`). 따라서 동적 풀 이름 생성·삭제(`CreateStoragePool`, 신규 `Absent` 풀을 자동 생성하는 `ProvisionNodeDisk`, `DeleteStoragePool`)는 **`FlowSchema/ark-pvc-create`가 `verbs: ["create", "patch"]`를 모두 포괄하고 전 `kube-apiserver` 엔드포인트 직접 `/metrics` 조회와 무재시작 베이스라인이 검증 가능한 범위(`quiescenceVerifiable == true`)에서만 활성화**하며, 실행 시 **(1) 전 엔드포인트 직접 `DryRun: ["All"]` 프로브로 `403 Forbidden` 개별 확인(`AllEnforced`)**, **(2a) Pass 1 조회로 전 엔드포인트 `ark-pvc-create`(`create`+`patch`) 및 `exempt` 실행 수 `0`건을 먼저 확정(`ObserveFenceInFlightZero`)**, **(2b) Pass 1 완료 직후 별도 후속 `/metrics` 조회(Pass 2)로 전 엔드포인트의 `POST|PATCH|APPLY` 누적 불확정 오류·타임아웃 카운터 무증가(`0`건)와 `process_start_time_seconds` 연속성을 재확인(`VerifyFenceQuiesced`, `SMUT-16c`)**한 경우에만 `Quiesced`로 전이하고, 미해소·불확정·불연속 시 즉시 Fail-Closed 중단(`AbortCreatePool` / `AbortDrainPool`)한다.
  - **신규(`Absent`) 풀 사전 펜스 예약 및 라이브 `StorageClass` 생성 후 해제**: 신규 풀 생성(`CreateStoragePool` 및 `Absent` 풀을 자동 생성하는 `ProvisionNodeDisk`) 시에도 조회와 Git 커밋 사이의 무펜스 TOCTOU 창(`SMUT-12`)과 타이머 가정 반례(`SMUT-13a`)를 없애기 위해 **먼저 임시 `ValidatingAdmissionPolicy/ark-pvc-fence-<pool>`을 설치 → 전 APIServer `AllEnforced` + 실측 `Quiesced` 검증 통과 → 고아 PVC `0`건 비캐시 쿼럼 조회(`VerifyZeroOrphanPVCsForCreate`) → Git `Active` 커밋 → Flux가 라이브 `StorageClass/<pool>`을 실제 생성한 직후에만 임시 예약 펜스를 해제(`ReleaseCreateFenceAfterLiveSC`)**한다.
  - **풀 삭제(`DeleteStoragePool`) 영구 툼스톤**: `force` 옵션을 전면 제거하고 `BeginDrainPool` → 전 APIServer `AllEnforced` + 실측 `Quiesced`(`~pvcAdmittedInFlight` 보장) → 라이브 `StorageClass` 펜스 삭제 → 비캐시 쿼럼 `0`-PVC 별도 검증(`VerifyZeroPVCsBeforeCommit`) → Git 풀 파일 삭제 및 `storage/infra/tombstones/<pool>.yaml` 영구 툼스톤 원자 커밋(`CommitDeletePoolToGit`)으로 분리하며, 삭제된 풀 이름은 영구 퇴역(`Tombstoned`)되어 재사용을 금지(`POOL_NAME_TOMBSTONED`)한다.
- **후보 B2 (기각: 무펜스 사전 조회, 단일 `DryRun` 즉시 조회, 또는 `--request-timeout` 타이머 만료만으로 인플라이트 쓰기 완료 가정)**:
  - 신규 풀 고아 PVC `0`건 조회 직후와 Git 커밋 사이에 외부 `Pending` PVC가 유입되어 신규 풀에 편입되며(`SMUT-12`), 미전파 APIServer(`SMUT-14`), 타이머 만료·API 타임아웃 후 지연 `etcd` 쓰기(`SMUT-13a..c`), `create` 전용 APF·`POST` 지표를 우회하는 Server-Side Apply `PATCH` PVC 생성(`SMUT-15a`, `SMUT-15b`), 또는 단일 `/metrics` `Gather()` 내 순차 수집 간 타임아웃 끼어들기(`SMUT-16a..c`)가 `0`-PVC 검증을 뚫고 신규 풀 편입 또는 영구 퇴역 풀 고착을 유발한다.
- **후보 B3 (기각: 단일 `./storage` Kustomization 또는 Stage 1 `HelmRelease` 유지 + K8s 직접 패치)**:
  - 미설치 Rook/Longhorn CRD 때문에 `HelmRelease` 활성화 자체가 Dry-Run 데드락에 빠지며(`SMUT-9`), 24시간 주기 Stage 1 재조정이 Day-2 기본 풀 설정을 덮어쓴다(`SMUT-8`).

| 평가 항목 | 후보 B1 (2계층 GitOps + 전 APIServer 실측 `Quiesced` 사전 예약·드레인·툼스톤) | 후보 B2 (무펜스 조회 / 단일 `DryRun` / 타이머 완료 가정) | 후보 B3 (단일 `./storage` / K8s 직접 패치) |
| :--- | :---: | :---: | :---: |
| 신규 클러스터 Stage 1 콜드 부트 및 24시간 재조정 무간섭 | ✓ | ✓ | — |
| Rook-Ceph / Longhorn 최초 활성화 시 미설치 CRD 데드락 차단 | ✓ | ✓ | — |
| Flux 객체별 비원자 기본 풀 전환 중 신규 볼륨/VM 오배치 방지 | ✓ | ✓ | — |
| 신규 풀 조회~생성 창 외부 고아 `Pending` PVC 편입 차단 (`SMUT-12`) | ✓ | — | — |
| 다중 APIServer 전파 지연(`SMUT-14`), 타이머/타임아웃 지연 `etcd` 저장(`SMUT-13a..c`), SSA `PATCH` 생성 우회(`SMUT-15a..b`) 및 단일 `/metrics` `Gather` 관측 찢김(`SMUT-16a..c`) 차단 | ✓ | — | — |

### 1.2 경계 C — Talos `v1.9.5` 노드 물리 디스크 탐색, 노드별 보고 격리, 하드웨어 고유 `stable_id` 전용화(`bus_path`/`by-path` 금지) 및 동일 슬롯·동일 용량 교체 방어

- **후보 C1 (채택: K8s 쓰기 권한 `0`개 `ark-disk-probe` + `TokenReview` 노드 귀속 검증 + 하드웨어 고유 WWN/시리얼 `stable_id` 전용 + 라이브 재검증)**:
  - 비특권 읽기 전용 `ark-disk-probe` DaemonSet(`UID 65532`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]`, 원시 `/dev/sdX` 미마운트)은 **어떠한 Kubernetes 쓰기 RBAC도 보유하지 않는다**. 투영된 ServiceAccount 토큰(`audience: ark-disk-probe`)으로 `NodeDiskProbeService.ReportNodeDisks`를 호출하면 컨트롤 플레인이 `TokenReview`와 실제 `Pod.spec.nodeName == req.node_name` 귀속을 대조해 타 노드 보고서 위변조를 차단한다(`PerNodeProbeIsolation`).
  - 물리 디스크 선택·클레임·Talos `UserVolumeConfig` CEL·Rook-Ceph `CephCluster` 디바이스 지정은 **오직 물리 매체에 각인된 하드웨어 고유 식별자(`(1)` WWN/NVMe EUI-64/NGUID `/dev/disk/by-id/wwn-*|nvme-eui.*|nvme-uuid.*` 또는 `(2)` 노드 내 중복 없는 비공백·비플레이스홀더 벤더+모델+하드웨어 시리얼 `/dev/disk/by-id/<bus>-<model>_<serial>`)와 `expected_size_bytes`로만 수행**한다(`NoSlotPathSelectorClaim`). **`NodeDisk.bus_path`와 `/dev/disk/by-path/...`는 UI 슬롯 진단 표시 전용**으로 격하하며 고유 하드웨어 ID가 없는 디스크는 `stable_id = ""`로 보고해 프로비저닝을 거부(`DISK_STABLE_ID_UNAVAILABLE`)한다.
  - 클레임 커밋이나 가이드 Talos 패치 발급 이후 **동일 슬롯(`sdb`, 동일 `bus_path`)에 동일 용량(`size_bytes`)의 다른 물리 디스크가 교체되더라도**, `disk.wwid`/`disk.serial` CEL과 `/dev/disk/by-id/<wwn-or-serial>` 경로가 교체 디스크와 매칭되지 않아 외부 디스크 오포맷이 원천 차단되고 클레임은 안전하게 `DEGRADED`로 전환된다(`ForeignOrSwappedDiskNeverWiped`).
- **후보 C2 (기각: 공용 `ConfigMap` 쓰기 Role 또는 `bus_path`/`/dev/disk/by-path` 폴백 허용)**:
  - 침해된 단일 노드 프로브가 타 노드 디스크 인벤토리를 위변조할 수 있고(`SMUT-6`), `bus_path`/`by-path` 폴백을 허용하면 동일 슬롯·동일 용량 교체 시 외부 디스크가 즉시 파괴된다(`SMUT-1`, `SMUT-2`, `SMUT-2b`).

| 평가 항목 | 후보 C1 (`NodeDiskProbeService` 격리 + 고유 WWN/시리얼 `stable_id` 전용) | 후보 C2 (공용 `ConfigMap` 쓰기 또는 `bus_path`/`by-path` 폴백) |
| :--- | :---: | :---: |
| 수동 `talosconfig` 시크릿 없이 기존 `v0.3.2` 클러스터 즉시 탐색 | ✓ | ✓ |
| 노드 A 프로브 침해 시 노드 B 디스크 보고서 위변조 차단 | ✓ | — |
| 클레임/가이드 패치 발급 후 **동일 슬롯·동일 용량** 디스크 교체 시 오포맷 차단 | ✓ | — |
| 프로브 통신 단절 또는 고유 하드웨어 ID 부재 시 Fail-Closed 거부 보장 | ✓ | — |

---

## 2. `ark-proto` `v0.4.0` 확정 가산 계약 (`ark-proto#2` `main` `713f48c` / PR `d8da3ee` 원문 100% 일치 · 동결)

> [!IMPORTANT]
> 아래 계약은 `buf lint`(`STANDARD`), `buf breaking --against '.git#branch=origin/main'`(`FILE`), Go 계약 테스트, TypeScript `tsc --noEmit` 및 교차 리뷰(`ship`)를 통과해 `ark-proto` `main`(`713f48c`, PR `d8da3ee`)에 머지된 동결 확정본 중 Day-2 스토리지 관련 원문이다(이미지 카탈로그 및 워크로드 `cloud-init` 계약은 Part A [phase6-glance-image-repo.md](./phase6-glance-image-repo.md) 참조). `.proto` 수정은 금지되며, `NodeDisk.bus_path` 필드는 UI 슬롯 위치 진단 표시 전용으로만 사용하고 절대 `stable_id`나 프로비저닝 셀렉터로 수용하지 않는다.

### 2.1 `proto/ark/v1/common.proto` — `ActionType` 스토리지 감사 이벤트 enum 가산 항목

```protobuf
  ACTION_TYPE_ENABLE_STORAGE_BACKEND = 23;
  ACTION_TYPE_DISABLE_STORAGE_BACKEND = 24;
  ACTION_TYPE_CREATE_STORAGE_POOL = 25;
  ACTION_TYPE_UPDATE_STORAGE_POOL = 26;
  ACTION_TYPE_DELETE_STORAGE_POOL = 27;
  ACTION_TYPE_SET_DEFAULT_STORAGE_POOL = 28;
  ACTION_TYPE_PROVISION_NODE_DISK = 29;
```

### 2.2 `proto/ark/v1/storage.proto` (확정 원문 — `StoragePool.draining = 12` 포함)

```protobuf
syntax = "proto3";

package ark.v1;

import "ark/v1/common.proto";
import "google/protobuf/timestamp.proto";

enum VolumeAccessMode {
  VOLUME_ACCESS_MODE_UNSPECIFIED = 0;
  VOLUME_ACCESS_MODE_RWO = 1;
  VOLUME_ACCESS_MODE_RWX = 2;
}

enum VolumeStatus {
  VOLUME_STATUS_UNSPECIFIED = 0;
  VOLUME_STATUS_PROVISIONING = 1;
  VOLUME_STATUS_BOUND = 2;
  VOLUME_STATUS_IN_USE = 3;
  VOLUME_STATUS_DEGRADED = 4;
}

message StoragePool {
  string name = 1;
  string csi_driver = 2;
  uint64 total_bytes = 3;
  uint64 used_bytes = 4;
  bool supports_rwx = 5;
  bool default_pool = 6;
  string backend_id = 7;
  uint32 bound_pvc_count = 8;
  string reclaim_policy = 9;
  string volume_binding_mode = 10;
  map<string, string> parameters = 11;
  bool draining = 12;
}

message Volume {
  string id = 1;
  string tenant_id = 2;
  string name = 3;
  string pool_name = 4;
  uint64 size_gib = 5;
  VolumeAccessMode access_mode = 6;
  VolumeStatus status = 7;
  string attached_workload_id = 8;
  uint32 import_progress_pct = 9;
  google.protobuf.Timestamp created_at = 10;
  ResourceRelations relations = 11;
}

message VolumeSnapshot {
  string id = 1;
  string tenant_id = 2;
  string volume_id = 3;
  string name = 4;
  uint64 restore_size_gib = 5;
  bool ready = 6;
  google.protobuf.Timestamp created_at = 7;
}

message ListStoragePoolsRequest {}

message ListStoragePoolsResponse {
  repeated StoragePool pools = 1;
}

message ListVolumesRequest {
  string tenant_id = 1;
}

message ListVolumesResponse {
  repeated Volume volumes = 1;
}

message CreateVolumeRequest {
  string tenant_id = 1;
  string name = 2;
  string pool_name = 3;
  uint64 size_gib = 4;
  VolumeAccessMode access_mode = 5;
  string source_image_url = 6;
}

message CreateVolumeResponse {
  Volume volume = 1;
  MutationReceipt receipt = 2;
}

message ResizeVolumeRequest {
  string tenant_id = 1;
  string id = 2;
  uint64 new_size_gib = 3;
}

message ResizeVolumeResponse {
  Volume volume = 1;
  MutationReceipt receipt = 2;
}

message DeleteVolumeRequest {
  string tenant_id = 1;
  string id = 2;
}

message DeleteVolumeResponse {
  MutationReceipt receipt = 1;
}

message CreateSnapshotRequest {
  string tenant_id = 1;
  string volume_id = 2;
  string name = 3;
}

message CreateSnapshotResponse {
  VolumeSnapshot snapshot = 1;
  MutationReceipt receipt = 2;
}

message WatchStorageRequest {
  string tenant_id = 1;
}

message WatchStorageResponse {
  WatchEventType event_type = 1;
  Volume volume = 2;
  string deleted_id = 3;
}

service StorageService {
  rpc ListStoragePools(ListStoragePoolsRequest) returns (ListStoragePoolsResponse);
  rpc ListVolumes(ListVolumesRequest) returns (ListVolumesResponse);
  rpc CreateVolume(CreateVolumeRequest) returns (CreateVolumeResponse);
  rpc ResizeVolume(ResizeVolumeRequest) returns (ResizeVolumeResponse);
  rpc DeleteVolume(DeleteVolumeRequest) returns (DeleteVolumeResponse);
  rpc CreateSnapshot(CreateSnapshotRequest) returns (CreateSnapshotResponse);
  rpc WatchStorage(WatchStorageRequest) returns (stream WatchStorageResponse);
}
```

### 2.3 `proto/ark/v1/storage_admin.proto` (확정 원문 — `force` 예약 제거 · `WatchNodeDisks` · `NodeDiskProbeService`)

```protobuf
syntax = "proto3";

package ark.v1;

import "ark/v1/common.proto";
import "ark/v1/storage.proto";
import "google/protobuf/timestamp.proto";

enum StorageBackendKind {
  STORAGE_BACKEND_KIND_UNSPECIFIED = 0;
  STORAGE_BACKEND_KIND_LOCAL_PATH = 1;
  STORAGE_BACKEND_KIND_NFS = 2;
  STORAGE_BACKEND_KIND_ISCSI = 3;
  STORAGE_BACKEND_KIND_LONGHORN = 4;
  STORAGE_BACKEND_KIND_ROOK_CEPH = 5;
}

enum StorageBackendStatus {
  STORAGE_BACKEND_STATUS_UNSPECIFIED = 0;
  STORAGE_BACKEND_STATUS_STANDBY = 1;
  STORAGE_BACKEND_STATUS_ACTIVATING = 2;
  STORAGE_BACKEND_STATUS_READY = 3;
  STORAGE_BACKEND_STATUS_SUSPENDING = 4;
  STORAGE_BACKEND_STATUS_DEGRADED = 5;
}

enum DiskClassification {
  DISK_CLASSIFICATION_UNSPECIFIED = 0;
  DISK_CLASSIFICATION_OS_PROTECTED = 1;
  DISK_CLASSIFICATION_IN_USE = 2;
  DISK_CLASSIFICATION_MOUNTED_ARK = 3;
  DISK_CLASSIFICATION_FREE_RAW = 4;
}

enum DiskTransport {
  DISK_TRANSPORT_UNSPECIFIED = 0;
  DISK_TRANSPORT_NVME = 1;
  DISK_TRANSPORT_SSD = 2;
  DISK_TRANSPORT_HDD = 3;
  DISK_TRANSPORT_VIRTIO = 4;
  DISK_TRANSPORT_SCSI = 5;
}

enum HciProvisionTarget {
  HCI_PROVISION_TARGET_UNSPECIFIED = 0;
  HCI_PROVISION_TARGET_LOCAL_PATH = 1;
  HCI_PROVISION_TARGET_LONGHORN = 2;
  HCI_PROVISION_TARGET_ROOK_CEPH = 3;
}

enum DiskClaimPhase {
  DISK_CLAIM_PHASE_UNSPECIFIED = 0;
  DISK_CLAIM_PHASE_UNCLAIMED = 1;
  DISK_CLAIM_PHASE_AWAITING_TALOS_MOUNT = 2;
  DISK_CLAIM_PHASE_PROVISIONING = 3;
  DISK_CLAIM_PHASE_READY = 4;
  DISK_CLAIM_PHASE_DEGRADED = 5;
}

message LocalPathNodeEntry {
  string node = 1;
  repeated string paths = 2;
}

message StorageBackend {
  string id = 1;
  string display_name = 2;
  StorageBackendKind kind = 3;
  string csi_driver = 4;
  string namespace = 5;
  bool enabled = 6;
  bool system_protected = 7;
  bool supports_rwx = 8;
  StorageBackendStatus status = 9;
  string status_detail = 10;
  uint32 ready_pods = 11;
  uint32 desired_pods = 12;
  uint32 pool_count = 13;
  uint32 bound_pvc_count = 14;
  repeated LocalPathNodeEntry local_path_map = 15;
}

message NfsPoolConfig {
  string server = 1;
  string share = 2;
  repeated string mount_options = 3;
}

message IscsiPoolConfig {
  string driver_type = 1;
  string portal = 2;
  string iqn = 3;
  string fs_type = 4;
  string chap_username = 5;
  string chap_password = 6;
  string driver_config_yaml = 7;
}

message LocalPathPoolConfig {
  repeated LocalPathNodeEntry node_path_map = 1;
}

message LonghornPoolConfig {
  uint32 number_of_replicas = 1;
  bool migratable = 2;
  string disk_selector = 3;
}

message RookCephPoolConfig {
  uint32 replica_size = 1;
  bool enable_cephfs_rwx = 2;
}

message NodeDisk {
  string node_name = 1;
  string dev_path = 2;
  string stable_id = 3;
  string wwn = 4;
  string serial = 5;
  string model = 6;
  uint64 size_bytes = 7;
  bool rotational = 8;
  DiskTransport transport = 9;
  uint32 partition_count = 10;
  string filesystem = 11;
  string mountpoint = 12;
  DiskClassification classification = 13;
  string claimed_by = 14;
  DiskClaimPhase claim_phase = 15;
  string bus_path = 16;
  google.protobuf.Timestamp observed_at = 17;
  uint64 report_generation = 18;
}

message ListStorageBackendsRequest {}

message ListStorageBackendsResponse {
  repeated StorageBackend backends = 1;
  repeated StoragePool pools = 2;
  bool talos_in_cluster_api_available = 3;
  bool single_node_cluster = 4;
}

message SetStorageBackendEnabledRequest {
  string backend_id = 1;
  bool enabled = 2;
}

message SetStorageBackendEnabledResponse {
  StorageBackend backend = 1;
  MutationReceipt receipt = 2;
}

message CreateStoragePoolRequest {
  string name = 1;
  StorageBackendKind backend_kind = 2;
  string reclaim_policy = 3;
  bool set_default = 4;
  NfsPoolConfig nfs = 5;
  IscsiPoolConfig iscsi = 6;
  LocalPathPoolConfig local_path = 7;
  LonghornPoolConfig longhorn = 8;
  RookCephPoolConfig rook_ceph = 9;
}

message CreateStoragePoolResponse {
  StoragePool pool = 1;
  StorageBackend backend = 2;
  MutationReceipt receipt = 3;
}

message UpdateStoragePoolRequest {
  string name = 1;
  LocalPathPoolConfig local_path = 2;
  NfsPoolConfig nfs = 3;
}

message UpdateStoragePoolResponse {
  StoragePool pool = 1;
  StorageBackend backend = 2;
  MutationReceipt receipt = 3;
}

message DeleteStoragePoolRequest {
  string name = 1;
  reserved 2;
  reserved "force";
}

message DeleteStoragePoolResponse {
  MutationReceipt receipt = 1;
}

message SetDefaultStoragePoolRequest {
  string name = 1;
}

message SetDefaultStoragePoolResponse {
  StoragePool default_pool = 1;
  MutationReceipt receipt = 2;
}

message WatchStorageBackendsRequest {}

message WatchStorageBackendsResponse {
  WatchEventType event_type = 1;
  StorageBackend backend = 2;
  StoragePool pool = 3;
  string deleted_pool_name = 4;
}

message ListNodeDisksRequest {
  string node_name = 1;
}

message ListNodeDisksResponse {
  repeated NodeDisk disks = 1;
  bool talos_in_cluster_api_available = 2;
  bool single_node_cluster = 3;
}

message ProvisionNodeDiskRequest {
  string node_name = 1;
  string dev_path = 2;
  string stable_id = 3;
  HciProvisionTarget target = 4;
  string pool_name = 5;
  bool set_default = 6;
  uint64 expected_size_bytes = 7;
}

message WatchNodeDisksRequest {
  string node_name = 1;
}

message WatchNodeDisksResponse {
  WatchEventType event_type = 1;
  string node_name = 2;
  string stable_id = 3;
  NodeDisk disk = 4;
}

message ProvisionNodeDiskResponse {
  NodeDisk disk = 1;
  StorageBackend backend = 2;
  StoragePool pool = 3;
  bool talos_patch_applied = 4;
  string guided_talos_patch_yaml = 5;
  string guided_talosctl_command = 6;
  MutationReceipt receipt = 7;
}

service StorageAdminService {
  rpc ListStorageBackends(ListStorageBackendsRequest) returns (ListStorageBackendsResponse);
  rpc SetStorageBackendEnabled(SetStorageBackendEnabledRequest) returns (SetStorageBackendEnabledResponse);
  rpc CreateStoragePool(CreateStoragePoolRequest) returns (CreateStoragePoolResponse);
  rpc UpdateStoragePool(UpdateStoragePoolRequest) returns (UpdateStoragePoolResponse);
  rpc DeleteStoragePool(DeleteStoragePoolRequest) returns (DeleteStoragePoolResponse);
  rpc SetDefaultStoragePool(SetDefaultStoragePoolRequest) returns (SetDefaultStoragePoolResponse);
  rpc WatchStorageBackends(WatchStorageBackendsRequest) returns (stream WatchStorageBackendsResponse);
  rpc ListNodeDisks(ListNodeDisksRequest) returns (ListNodeDisksResponse);
  rpc WatchNodeDisks(WatchNodeDisksRequest) returns (stream WatchNodeDisksResponse);
  rpc ProvisionNodeDisk(ProvisionNodeDiskRequest) returns (ProvisionNodeDiskResponse);
}

message ReportNodeDisksRequest {
  string node_name = 1;
  uint64 report_generation = 2;
  google.protobuf.Timestamp observed_at = 3;
  repeated NodeDisk disks = 4;
}

message ReportNodeDisksResponse {
  bool accepted = 1;
  uint64 accepted_generation = 2;
}

message ProbeNodeDisksRequest {}

message ProbeNodeDisksResponse {
  string node_name = 1;
  uint64 report_generation = 2;
  google.protobuf.Timestamp observed_at = 3;
  repeated NodeDisk disks = 4;
}

service NodeDiskProbeService {
  rpc ReportNodeDisks(ReportNodeDisksRequest) returns (ReportNodeDisksResponse);
  rpc ProbeNodeDisks(ProbeNodeDisksRequest) returns (ProbeNodeDisksResponse);
}
```

---

## 3. Stage 1 상세 설계 — Day-2 스토리지 백엔드, 사전 펜스 기반 신규 풀 생성, 비원자 기본 풀 전환, 타이머 분리형 인플라이트 해소 검증 드레인 & 영구 툼스톤

### 3.1 Flux 소유권 분리 아키텍처 및 Talos `v1.9.5` CSI PSA 보강

```mermaid
flowchart TD
    subgraph BOOT["GitHub: ark-bootstrap (ark-stage-1-csi-git, 24h, prune: true)"]
        NS["5 CSI Namespaces<br/>(enforce: privileged + prune: disabled)"]
        HR_REPO["4 Flux HelmRepositories<br/>(csi-driver-nfs, democratic-csi, longhorn, rook-release)"]
        LP_DEP["local-path-provisioner Deployment + RBAC<br/>+ PVC/ark-state-git (storageClassName: local-path)"]
        LP_SEED["Bootstrap Seeds ONLY (ssa: IfNotPresent + prune: disabled)<br/>StorageClass/local-path + ConfigMap/local-path-config"]
    end

    subgraph STATE["Internal Bare Repo: state.git (ark-control-plane)"]
        INFRA["Kustomization/ark-storage-infra<br/>(path: ./storage/infra, prune: true, wait: false)<br/>- 4 CSI HelmReleases (suspend true/false)<br/>- ConfigMap/local-path-config (Override)<br/>- All StorageClasses (draining / default annotations)<br/>- Pool Tombstone ValidatingAdmissionPolicies<br/>- Hardware-Unique Stable-ID Disk Claim ConfigMaps"]
        CLUSTERS["Kustomization/ark-storage-clusters<br/>(path: ./storage/clusters, dependsOn: ark-storage-infra,<br/>prune: true, wait: false, retryInterval: 15s)<br/>- CephCluster (/dev/disk/by-id fullpath ONLY) + CephBlockPool<br/>- Longhorn Node Disk Specs"]
        INFRA --> CLUSTERS
    end

    LP_SEED -.->|"Stage 1 최초 생성만 수행<br/>이후 존재 시 100% 스킵"| INFRA
```

1. **Talos `v1.9.5` CSI 네임스페이스 `privileged` PSA 레이블 보강 (`ark-os-image`)**:
   - 4개 대기 CSI `Namespace`(`csi-nfs`, `democratic-csi`, `longhorn-system`, `rook-ceph`) 모두에 `pod-security.kubernetes.io/{enforce,audit,warn}: privileged`와 `kustomize.toolkit.fluxcd.io/prune: disabled`를 부여한다.
2. **`state.git` 디렉터리 레이아웃 (`./storage/`)**:
   ```text
   storage/
     infra/
       backends/
         local-path-config.yaml               # ConfigMap/local-path-storage/local-path-config (prune: disabled)
         csi-driver-nfs.yaml                  # HelmRelease/csi-nfs/csi-driver-nfs (prune: disabled)
         democratic-csi.yaml                  # HelmRelease/democratic-csi/democratic-csi (prune: disabled)
         longhorn.yaml                        # HelmRelease/longhorn-system/longhorn (prune: disabled)
         rook-ceph.yaml                       # HelmRelease/rook-ceph/rook-ceph (prune: disabled)
       pools/
         local-path.yaml                      # StorageClass/local-path (prune: disabled)
         <pool-name>.yaml                     # Day-2 StorageClass (사전 펜스 생성 · 정지 장벽 드레인 검증 후 삭제)
       tombstones/
         <pool-name>.yaml                     # 삭제된 풀 영구 퇴역 툼스톤 (ValidatingAdmissionPolicy + Binding, prune: disabled)
       claims/
         <node>--<stable-id-sha256-12>.yaml   # 고유 하드웨어 WWN/시리얼 stable_id 기반 HCI 디스크 상호배제 클레임
     clusters/
       .gitkeep
       rook-ceph-cluster.yaml                 # CephCluster/rook-ceph/rook-ceph (/dev/disk/by-id/<wwn-or-serial> 전용; by-path 금지)
       rook-ceph-pool-<name>.yaml             # CephBlockPool / CephFilesystem
   ```
3. **`EnsureStorageInfraSeed` 무중단 마이그레이션 & `FluxNotifier` 확장**:
   - `ark-control-plane` 기동 시 `storage/infra/pools/local-path.yaml`이 아직 없으면 라이브 `StorageClass/local-path`, `ConfigMap/local-path-config`, 4개 `HelmRelease`에 `kustomize.toolkit.fluxcd.io/prune: disabled`를 먼저 스탬핑한 뒤 `./storage/infra/**` 초기 시드 커밋을 기록한다.
   - 동시에 크래시 복구 스위퍼(`ReconcileOrphanPoolCreateFences`)를 1회 실행해 `ark.cloud/pool-create-reservation` 레이블이 붙은 임시 `ValidatingAdmissionPolicy` 중 (a) `state.git`에 풀 파일도 없고 툼스톤도 없는(`Absent`) 미완성 생성 예약 펜스는 즉시 회수하고, (b) `state.git`에 `Active`로 커밋된 풀은 라이브 `StorageClass/<pool>` 존재를 확인한 뒤 해제한다(`ark.cloud/pool-tombstone` 영구 툼스톤은 절대 제거하지 않는다).
   - `Receiver/ark-tenant-webhook` 및 `Role/ark-flux-kustomization-reader`는 `[ark-tenants, ark-storage-infra, ark-storage-clusters]`만 대상으로 확장한다(`ark-static-infra` 제외 유지).
   - 컨트롤 플레인 내부의 모든 `StorageAdminService` 변경 RPC(`CreateStoragePool`, `DeleteStoragePool`, `SetDefaultStoragePool`, `SetStorageBackendEnabled`, `UpdateStoragePool`, `ProvisionNodeDisk`)는 단일 관리 라이프사이클 뮤텍스(`storageAdminMu`)로 직렬화하여 관리자 간 동시 펜스 충돌을 원천 배제하되, 외부 Kubernetes 클라이언트의 비동기 PVC 생성·바인딩과 Flux 재조정은 전 구간 비차단 병렬로 안전하게 공존한다.

### 3.2 다중 `kube-apiserver` 승인 펜스 전파 검증, `POST`+`PATCH`(SSA) 포괄 APF 및 2단계 분리 `/metrics` 기반 인플라이트 쓰기 해소 실측 (`AllEnforced` → `ObserveFenceInFlightZero` → `VerifyFenceQuiesced`)

Kubernetes `v1.32.3`에서 외부 클라이언트가 새 `PersistentVolumeClaim`을 생성하는 API 진입점은 표준 `POST`(`RequestInfo.Verb = "create"`, `/metrics` `verb="POST"`)뿐만 아니라 **존재하지 않는 PVC에 대한 Server-Side Apply `PATCH`**(`Content-Type: application/apply-patch+yaml`)를 포함한다: `requestinfo.go:123-170`이 요청을 `RequestInfo.Verb = "patch"`(`subresource=""`)로 분류해 APF(`WithPriorityAndFairness`)를 먼저 통과시킨 뒤, `handlers/patch.go:580-652`가 미존재 객체에 대해 `admission.Create`(`ValidatingAdmissionPolicy` CEL)와 `etcd3.store.Create`를 실행하며 `endpoints/metrics/metrics.go`(`CanonicalVerb` + `cleanVerb`)는 이를 `verb="APPLY"`(일반 패치는 `verb="PATCH"`)로 기록한다(`PUT`은 `pkg/registry/core/persistentvolumeclaim/strategy.go`에서 `AllowCreateOnUpdate() == false`이므로 미존재 PVC 생성이 불가능하며 즉시 `404`로 거부된다). 또한 `--request-timeout`은 HTTP 대기 제한일 뿐 `etcd` v3.5 Raft 커밋 상한이 아니며, `prometheus/client_golang v1.19.1`의 `Registry.Gather()`(`registry.go:412-521`)는 메트릭 패밀리를 순차 수집하므로 단일 `/metrics` 응답 한 번으로는 `오류 카운터 0 조회 → 인플라이트 요청 타임아웃(오류 증가 + 실행 좌석 반환) → 실행 수 0 조회` 순서를 배제할 수 없다. 따라서 신규 풀 사전 예약(3.3절)과 풀 드레인(3.4절)은 공통으로 **`ActivateAndVerifyPoolFenceQuiescence(ctx, poolName, mode)`** 2단계 분리 관측 프로토콜을 통과하고 검증 가능한 클러스터 범위에서만 동작한다:

```mermaid
sequenceDiagram
    participant CP as ark-control-plane<br/>(storageAdminMu)
    participant API1 as kube-apiserver #1<br/>(Direct IP:6443 + /metrics)
    participant API2 as kube-apiserver #N<br/>(Direct IP:6443 + /metrics)
    participant ETCD as etcd Quorum

    Note over CP,ETCD: 0. 범위 게이트: FlowSchema/ark-pvc-create(verbs: create+patch) 활성 + 전 APIServer 베이스라인 B_i(POST|PATCH|APPLY 불확정 0건·무재시작) 확인
    Note over API2,ETCD: 펜스 활성화 직전 API2에서 이미 승인된 인플라이트 POST 또는 SSA PATCH 요청 R0 존재 가능
    CP->>ETCD: 1. ValidatingAdmissionPolicy + Binding 설치 (ark-pvc-fence-<pool>, failurePolicy: Fail, prune: disabled)
    CP->>ETCD: 2. EndpointSlice(default/kubernetes) + Endpoints + Ready control-plane Nodes + apiserver Pods 1:1 대조
    CP->>API1: 3a. Direct TCP Dial -> ark-images DryRun:["All"] PVC CREATE/APPLY 프로브 -> 403 Forbidden
    CP->>API2: 3b. Direct TCP Dial -> ark-images DryRun:["All"] PVC CREATE/APPLY 프로브 -> 403 Forbidden (AllEnforced!)
    Note over CP,ETCD: AllEnforced 이후 전 서버 신규 POST 및 SSA PATCH 생성 승인 100% 차단
    CP->>API1: 4a. [Pass 1] Direct GET /metrics -> ark-pvc-create(create+patch) + exempt executing==0 확인
    CP->>API2: 4b. [Pass 1] Direct GET /metrics -> 전 서버 executing==0 선확정 (InFlightZeroObserved; Pass 1 오류 카운터는 불신!)
    CP->>API1: 5a. [Pass 2 별도 후속 조회] Direct GET /metrics -> POST|PATCH|APPLY 누적 오류·종료 무증가(0) & process_start_time==B_1 확인
    CP->>API2: 5b. [Pass 2 별도 후속 조회] Direct GET /metrics -> POST|PATCH|APPLY 누적 오류·종료 무증가(0) & process_start_time==B_N 확인 (Quiesced!)
    CP->>ETCD: 6. 비캐시 쿼럼 List(PVC, ResourceVersion: "") 전 네임스페이스 실행
```

1. **단계 (0) — 동적 풀 이름 생성·삭제 활성화 범위 게이트 (`quiescenceVerifiable`, 미충족 시 Fail-Closed 비활성화)**:
   - `CreateStoragePool`, 아직 존재하지 않는 `Absent` 풀을 자동 생성하는 `ProvisionNodeDisk`, 그리고 `DeleteStoragePool`은 모든 컨트롤 플레인 `kube-apiserver`에서 사전 승인된 PVC `POST` 및 Server-Side Apply `PATCH` 쓰기의 완료 여부를 실제로 판정할 수 있는 아래 조건이 **전부 충족될 때만 활성화**한다(이미 `Active`인 기존 풀의 기본 풀 전환 `SetDefaultStoragePool`, CSI 활성화 `SetStorageBackendEnabled(true)`, `local-path`/NFS 설정 갱신 `UpdateStoragePool`, 기존 `Active` 풀로의 디스크 추가는 풀 이름 생성·퇴역 경합이 없으므로 영향받지 않는다):
     1. **`create` + `patch` 통합 APF 분류 규칙 설치 및 무충돌 확인**: Stage 3(`ark-core.yaml`)가 정적 배포하는 `PriorityLevelConfiguration/ark-pvc-create` 및 `FlowSchema/ark-pvc-create`(`flowcontrol.apiserver.k8s.io/v1`, `matchingPrecedence: 3`, 모든 주체의 **`verbs: ["create", "patch"]`**, `apiGroups: [""]`, `resources: ["persistentvolumeclaims"]` 매칭)가 활성(`Dangling != True`) 상태이고 `spec.rules`에 `"create"`와 `"patch"`가 모두 포함되어 있는지 실측 검증한다(구형 `create` 전용 `FlowSchema`는 즉시 비적격 처리). 또한 `matchingPrecedence <= 3` 구간에 내장 `exempt`(`1`, `system:masters` 전용)·`probes`(`2`, 비리소스 헬스체크 전용)·`ark-pvc-create`(`3`) 외의 경쟁 리소스 `FlowSchema`가 없어야 한다(`ark-control-plane` 자신은 `SA/ark-system/ark-control-plane`으로 실행되어 비-PVC 조회 시 `exempt`와 `ark-pvc-create` 좌석을 점유하지 않는다).
     2. **컨트롤 플레인 노드·엔드포인트·정적 파드 1:1 정합성 및 직접 `/metrics` 가시성**: 비캐시 쿼럼 읽기(`ResourceVersion: ""`)로 확인한 `Ready` 컨트롤 플레인 `Node`의 `InternalIP` 집합, `default/kubernetes` `EndpointSlice` 및 `Endpoints` 주소 집합, `kube-system` `kube-apiserver` 정적 미러 파드 집합이 1:1로 일치하고 모두 `Ready == True`여야 하며, 각 `<endpointIP>:<endpointPort>/metrics` 직접 TLS 조회에서 `apiserver_flowcontrol_current_executing_requests`, `apiserver_request_total`, `apiserver_request_terminations_total`, `process_start_time_seconds` 메트릭 패밀리가 정상 노출되어야 한다(미업그레이드 클러스터나 외부 관리형 API 서버 등 미충족 환경에서는 타이머 추측으로 우회하지 않고 즉시 **`FAILED_PRECONDITION: POOL_QUIESCENCE_VERIFICATION_UNSUPPORTED`**로 거부한다).
     3. **무결한 쓰기 결정성 베이스라인 (과거 `POST|PATCH|APPLY` 불확정 PVC 쓰기 및 미귀속 재시작 `0`건)**: 각 `kube-apiserver` $A_i$의 사전 베이스라인 스냅샷 $B_i = (\text{podUID}_i, \text{restartCount}_i, \text{processStartTime}_i, \text{errCounters}_i)$에서 (a) 비-DryRun `persistentvolumeclaims`(`subresource=""`) 변경 요청(`verb \in {"POST", "PATCH", "APPLY"}` — `cleanVerb`가 Server-Side Apply `PATCH`를 `"APPLY"`로 정규화하므로 세 동사 모두 필수 합산)의 누적 불확정 결과 카운터 — `apiserver_request_terminations_total{verb=~"POST|PATCH|APPLY",group="",resource="persistentvolumeclaims",subresource=""}` 합계, `etcd_request_errors_total{type="persistentvolumeclaims",operation=~"create|update|patch"}`(노출 시) 합계, 그리고 확정 결과 코드(`{200,201,202,400,401,403,404,409,415,422,429}`) 이외의 모든 `apiserver_request_total{verb=~"POST|PATCH|APPLY",group="",version="v1",resource="persistentvolumeclaims",subresource="",dry_run=""}`(`500`, `502`, `503`, `504`, `499`, `0` 등) 합계 — 가 모두 **`0`**이어야 하고, (b) `etcd`(Talos `machined` 시스템 서비스)가 기동된 상태에서 `kube-apiserver`만 단독 재시작되어 인메모리 카운터가 초기화된 이력이 없어야 한다(다중 노드 HA에서는 모든 `kube-apiserver`의 `RestartCount == 0`; 단일 노드에서는 `RestartCount == 0`이거나 `lastState.terminated.finishedAt <= min(kube-controller-manager.running.startedAt, kube-scheduler.running.startedAt)`인 전체 OS 재부팅만 허용). 위반 시 **`FAILED_PRECONDITION: APISERVER_PVC_WRITE_INDETERMINATE`**로 즉시 거부한다.
2. **공통 `ValidatingAdmissionPolicy` + `Binding` 매니페스트 (`ark-pvc-fence-<pool>`)**:
   - 모든 풀 이름 `<pool>`은 RFC-1123 DNS 레이블(`^(?:[a-z0-9]|[a-z0-9][-a-z0-9]*[a-z0-9])$`, 최대 `45`자 — `ark-pvc-fence-<pool>` `63`자 이내 보장 및 CEL 따옴표 이스케이프 불필요)만 허용한다.
   - 미존재 PVC에 대한 Server-Side Apply `PATCH`는 `handlers/patch.go:580-652`에서 `request.operation == 'CREATE'`로 평가되며, 추가로 `operations: ["CREATE", "UPDATE"]`를 매칭하되 기존 고아 PVC 정리(finalizer 제거 등 `oldObject.spec.storageClassName == '<pool>'`인 객체 갱신)는 허용하고 신규 생성 및 `<pool>`로의 클래스 변경만 정확히 차단한다:
   ```yaml
   apiVersion: admissionregistration.k8s.io/v1
   kind: ValidatingAdmissionPolicy
   metadata:
     name: ark-pvc-fence-<pool>
     labels:
       ark.cloudos.io/managed: "true"
       ark.cloud/pool-fence: "<pool>"
       # 신규 생성 예약 시: ark.cloud/pool-create-reservation: "<pool>"
       # 드레인/영구 퇴역 시: ark.cloud/pool-tombstone: "<pool>"
     annotations:
       kustomize.toolkit.fluxcd.io/prune: disabled
   spec:
     failurePolicy: Fail
     matchConstraints:
       resourceRules:
         - apiGroups: [""]
           apiVersions: ["v1"]
           operations: ["CREATE", "UPDATE"]
           resources: ["persistentvolumeclaims"]
           scope: Namespaced
     validations:
       - expression: >-
           !(
             (request.operation == 'CREATE' && has(object.spec.storageClassName) && object.spec.storageClassName == '<pool>') ||
             (request.operation == 'UPDATE' && (!has(oldObject.spec.storageClassName) || oldObject.spec.storageClassName != '<pool>') && has(object.spec.storageClassName) && object.spec.storageClassName == '<pool>')
           )
         message: "StoragePool '<pool>' is fenced by Ark admission guard; creating PVCs targeting storageClassName '<pool>' is forbidden."
         reason: Forbidden
   ---
   apiVersion: admissionregistration.k8s.io/v1
   kind: ValidatingAdmissionPolicyBinding
   metadata:
     name: ark-pvc-fence-<pool>
     labels:
       ark.cloudos.io/managed: "true"
       ark.cloud/pool-fence: "<pool>"
     annotations:
       kustomize.toolkit.fluxcd.io/prune: disabled
   spec:
     policyName: ark-pvc-fence-<pool>
     validationActions: [Deny]
   ```
3. **단계 (1) — 모든 컨트롤 플레인 `kube-apiserver` 엔드포인트 열거 및 개별 직접 프로브 (`Partial` → `AllEnforced`)**:
   - `kubernetes.default.svc`(`10.96.0.1:443`)나 Talos 로컬 `KubePrism`(`127.0.0.1:7445`)을 경유한 단일 프로브는 로드밸런서가 이미 정책이 반영된 API 서버 1대만 적중시키고 아직 인포머 캐시가 뒤처진 다른 API 서버(`Partial`)를 놓칠 수 있다(`SMUT-14`).
   - 열거된 **모든** `<endpointIP>:<endpointPort>` 각각에 커스텀 `DialContext`(고정 IP:Port 직접 TCP 연결, `TLSClientConfig.ServerName = "kubernetes.default.svc"` 및 클러스터 루트 CA 검증 유지)로 직접 연결해 `ark-images` 네임스페이스 합성 PVC(`spec.storageClassName: "<pool>"`)를 **`DryRun: ["All"]` 옵션**(`25ms..500ms` 지수 백오프, 최대 `10s`)으로 전송한다. `etcd` 쓰기 `0`건으로 **모든 엔드포인트가 빠짐없이 `ark-pvc-fence-<pool>` 정책 위반(`403 Forbidden`)을 반환함을 실측 확인**한 시점(이 프로브 응답이 모두 돌아온 뒤에야 단계 `2a`를 시작하므로 프로브 자신의 APF 실행 좌석도 이미 반환됨)에만 `AllEnforced`로 전이하며, 단 하나라도 미반영·연결 불가 시 **`FAILED_PRECONDITION: APISERVER_FENCE_PROPAGATION_FAILED`**로 `AbortCreatePool` / `AbortDrainPool`을 수행한다.
4. **단계 (2) — `Gather()` 관측 찢김을 원천 배제하는 2단계 분리 `/metrics` 조회 프로토콜 (`ObserveFenceInFlightZero` → `VerifyFenceQuiesced` → `Quiesced`)**:
   - `kube-apiserver` 필터 체인(`WithTimeoutForNonLongRunningRequests` → `WithPriorityAndFairness` → `InstrumentRouteFunc` → `handlers.{CreateResource,PatchResource}`[CEL 승인 → `etcd3.store.Create`]) 구조상, 각 엔드포인트 $A_i$가 `AllEnforced`에 도달하기 **이전에** CEL 승인을 통과한 모든 `POST` 및 Server-Side Apply `PATCH` 요청은 `AllEnforced` 시점에 이미 `priority_level \in {"ark-pvc-create", "exempt"}`의 **`apiserver_flowcontrol_current_executing_requests`** 좌석을 점유하고 있으며, `etcd3.store.Create` 반환 및 `apiserver_request_total` 기록(또는 타임아웃 시 `apiserver_request_terminations_total` 기록)이 **모두 끝난 뒤에야** `WithPriorityAndFairness`의 `defer`에서 실행 좌석을 해제한다.
   - 그러나 단일 `/metrics` HTTP 조회 안에서 실행 수와 오류 카운터를 한꺼번에 판정하면 `client_golang v1.19.1` `Registry.Gather()`의 순차 수집 특성 때문에 **`오류 카운터 == 0 수집` → `인플라이트 요청 타임아웃(오류 카운터 +1 증가 & 실행 좌석 0 반환)` → `실행 수 == 0 수집`** 순서로 불확정 쓰기가 은폐될 수 있으므로(`SMUT-16a`, `SMUT-16b`), 반드시 아래 **두 번의 분리된 전체 서버 조회 단계(Pass 1 → Pass 2)**를 엄격한 선후 관계로 수행한다:
     - **단계 (2a) Pass 1 — 전 엔드포인트 `in_flight == 0` 선확정 (`ObserveFenceInFlightZero` → `InFlightZeroObserved`)**: 유한 폴링 기한(`--fence-drain-poll-timeout`, 기본 `15s`, `100ms` 간격 — **단순 RPC 폴링 기한일 뿐 절대 저장 완료 보장 타이머가 아님!**) 동안 모든 엔드포인트 $A_1, \dots, A_N$의 `/metrics`를 조회하여, 한 패스 내 **모든** $A_i$에서 `apiserver_flowcontrol_current_executing_requests{priority_level \in {"ark-pvc-create","exempt"}} == 0`(`create` + `patch` 모두 포함)이 관측될 때까지 대기한다. **Pass 1 응답에 함께 찍힌 오류 카운터는 절대 신뢰하지 않으며**, 폴링 기한이 만료(`ExpireFenceWaitTimer` → `WaitElapsed`)될 때까지 단 하나의 $A_i$라도 `executing > 0`이거나 `/metrics` 조회에 실패하면 **즉시 `DEADLINE_EXCEEDED: APISERVER_INFLIGHT_PVC_NOT_DRAINED`로 `AbortCreatePool` / `AbortDrainPool` Fail-Closed 중단**을 수행한다(`SMUT-13a`, `SMUT-13b`, `SMUT-15a`, `SMUT-15b`).
     - **단계 (2b) Pass 2 — Pass 1 완료 직후 별도 후속 `/metrics` 재조회 (`VerifyFenceQuiesced` → `Quiesced`)**: 모든 $A_1, \dots, A_N$에 대한 Pass 1 HTTP 응답 수신이 **완전히 종료된 시각($t_{2a}^{\text{done}}$) 이후**에($t_{2b}^{\text{start}} > t_{2a}^{\text{done}}$), 모든 엔드포인트 $A_1, \dots, A_N$에 **별도의 새 `GET /metrics` 요청**(및 비캐시 미러 파드 조회)을 전송한다. Pass 2에서 **모든** $A_i$가 `(1)` **프로세스·파드 연속성 유지**(`process_start_time_seconds == B_i.processStartTime`, `pod.UID == B_i.podUID`, `RestartCount == B_i.restartCount`; `SMUT-16c`)와 `(2)` **`POST|PATCH|APPLY` 누적 불확정 오류·타임아웃 카운터 무증가(`== B_i.errCounters == 0`, `etcd_request_errors_total{type="persistentvolumeclaims",operation=~"create|update|patch"}` 포함)**를 동시에 만족할 때만 `Quiesced`로 전이한다. 모든 사전 승인 요청은 $t^* \le t_{2a}^{\text{done}} < t_{2b}^{\text{start}}$ 이전에 이미 실행 좌석을 반환했고 좌석 반환 전에 오류·종료 카운터 갱신이 완료되므로, $t_{2b}^{\text{start}}$ 이후 시작된 Pass 2 `Gather()`에서는 단조 증가 카운터의 누락이 원천 불가능하다. 단 하나의 $A_i$에서라도 카운터 증가(`> 0`), `process_start_time_seconds` 변경, 또는 조회 실패가 감지되면 **즉시 `FAILED_PRECONDITION: APISERVER_PVC_WRITE_INDETERMINATE`로 `AbortCreatePool` / `AbortDrainPool` Fail-Closed 중단**을 수행한다(`SMUT-13c`, `SMUT-16a..c`).

### 3.3 사전 펜스 예약 및 조회·생성 분리를 적용한 신규 풀 생성, 외부 풀 & 비원자 기본 풀 전환 (`CreateStoragePool`, `ProvisionNodeDisk`, `SetDefaultStoragePool`)

1. **퇴역(`Tombstoned`) 이름 영구 재사용 금지 및 신규(`Absent`) 풀 사전 펜스 예약 프로토콜 (`r3 Finding #1` & `#21 r1/#21 r2` 해소 · `SMUT-4b`, `SMUT-12`, `SMUT-13a`, `SMUT-13c`, `SMUT-15a`, `SMUT-16a`, `SMUT-16c`)**:
   - **`Tombstoned` 이름 영구 거부**: `storage/infra/tombstones/<pool>.yaml`(또는 `ark.cloud/pool-tombstone: "<pool>"`이 붙은 라이브 `ValidatingAdmissionPolicy/ark-pvc-fence-<pool>`)이 존재하는 삭제 이력 풀 이름은 **`CreateStoragePool`과 `ProvisionNodeDisk` 모두에서 즉시 `ALREADY_EXISTS: POOL_NAME_TOMBSTONED`로 영구 거부**한다.
   - **신규(`Absent`) 풀 6단계 사전 펜스 예약·2단계 실측 `Quiesced`·생성·사후 해제 프로토콜** (`CreateStoragePool` 및 아직 존재하지 않는 `Absent` 풀을 자동 생성하는 `ProvisionNodeDisk` 공통):
     ```text
     [Absent] (3.2절 단계 0 검증 가능 범위 quiescenceVerifiable 확인; 미지원 시 즉시 거부)
        |-- (a) BeginCreatePool (Creating 예약): 임시 VAP + Binding(ark-pvc-fence-<pool>, prune:disabled) 설치
        v
     [Creating: Partial -> AllEnforced -> (WaitElapsed) -> ObserveFenceInFlightZero -> VerifyFenceQuiesced]
        |-- 3.2절 전 APIServer DryRun 거부(AllEnforced) -> [Pass 1] 전 서버 executing(create+patch)==0 확정
        |       -> [Pass 2 별도 후속 조회] POST|PATCH|APPLY 누적 오류 무증가(0) & process_start_time 불변 재확인
        |     +-- 전파 실패 / 폴링 기한 만료 시 미해소 / Pass 2 불확정 오류 증가 / 프로세스 불연속 / 범위 상실 --+
        v                                                                                                    |
     [Creating: Quiesced (신규 POST/SSA PATCH 차단 + 미완료·불확정 쓰기 0건 2단계 실측 확정)]                 |
        |-- (b) VerifyZeroOrphanPVCsForCreate (별도 전이):                                                   |
        |       비캐시 쿼럼 List(PVC, ResourceVersion:"") 전 네임스페이스 고아 PVC 검사                      |
        |     +-- Pending / Bound / Terminating PVC >= 1건 발견 -------------------------------------------->+--> (c2) AbortCreatePool
        |     |                                                                                                   임시 VAP/Binding 삭제 +
        |     +-- 0건 확정 (createVerified = true)                                                                Absent 복원 및 Fail-Closed 반환
        v                                                                                                         (POOL_NAME_HAS_ORPHAN_PVCS /
     [Creating: createVerified = true (임시 예약 펜스 계속 유지!)]                                                 APISERVER_INFLIGHT_* / *_INDETERMINATE)
        |-- (c1) CommitCreatePoolToGit (별도 전이):
        |        state.git에 storage/infra/pools/<pool>.yaml (Active) 커밋 + FluxNotifier 호출
        |        (중요: Flux가 라이브 StorageClass/<pool>을 만들 때까지 임시 VAP/Binding 계속 유지!)
        v
     [Active: 라이브 SC 대기 중 (임시 예약 펜스 활성 유지)]
        |-- Flux ark-storage-infra 재조정 완료 -> 비캐시 Get(StorageClass/<pool>) 존재 확인
        |-- (d) ReleaseCreateFenceAfterLiveSC: 라이브 StorageClass/<pool> 확인 직후 임시 VAP/Binding 삭제
        v
     [Active: 라이브 StorageClass 준비 완료 · 정상 할당 개방]
     ```
     - 이로써 조회(`VerifyZeroOrphanPVCsForCreate`)와 Git 생성 커밋(`CommitCreateNfsPoolToGit` / `ProvisionDiskFor*`), 나아가 Flux가 라이브 `StorageClass/<pool>`을 만들기 전까지의 전 구간에서 외부 고아 `Pending` PVC 및 타이머 만료 후 지연 커밋 쓰기가 신규 풀에 편입될 수 있는 창이 완전히 제거된다(`NoPendingOrBoundPVCOnTombstonedPool`).
2. **대기 CSI 원클릭 활성화/일시중지 (`SetStorageBackendEnabled`) 및 외부/로컬 풀 세부 규칙**:
   - **CSI 활성화/일시중지**: `storage/infra/backends/<id>.yaml`의 `spec.suspend`를 전환 커밋하고 `WatchStorageBackends`로 `STANDBY -> ACTIVATING -> READY / DEGRADED`를 스트리밍한다. 소속 풀(`Active`/`Draining`), `Bound`·`Pending`·인플라이트 PVC, 또는 클레임된 HCI 디스크가 하나라도 남아 있으면 일시중지를 거부한다(`ActivePVCsBlockDeleteAndSuspend`; 소속 풀이 `Tombstoned`이고 PVC가 `0`건이면 영구 `ValidatingAdmissionPolicy`는 `kube-apiserver`가 독립 강제하므로 CSI 파드만 안전하게 일시중지 가능).
   - **NFS (`csi-driver-nfs`)**: 클라우드 메타데이터(`169.254.0.0/16`, `fe80::/10`), 루프백(`127.0.0.0/8`, `::1`), K8s Pod/Service/Join 대역 및 클러스터 `Node.InternalIP`를 차단하고, 정규화된 `/...` `share`와 화이트리스트 `mount_options`를 검증한 뒤 `StorageClass`(`provisioner: nfs.csi.k8s.io`)와 `csi-driver-nfs` 활성화를 단일 커밋으로 기록한다.
   - **iSCSI / SAN (`democratic-csi`)**: CHAP 자격증명과 드라이버 YAML은 `Secret/democratic-csi/<pool>-driver-config`(`prune: disabled`)에만 격리 저장하고 Git에는 `existingConfigSecret` 참조와 `StorageClass`만 커밋한다.
   - **`local-path` 경로 편집**: `/var/lib/...` 또는 `/var/mnt/...` 하위 정규화 경로만 허용하며 `/var/lib/{etcd,kubelet,containerd,cni,openvswitch,ovs-config,rook}` 중첩을 차단한다.
3. **객체별 비원자 Flux 기본 풀 전환과 명시적 `storageClassName` 고정 (`GitExactlyOneDefaultPool`, `LiveDefaultConvergedWhenSynced`, `NewArkPVCsAlwaysExplicitClass`)**:
   - `SetDefaultStoragePool`은 대상 풀 백엔드가 `READY`(HCI 풀은 준비된 디스크/클러스터 보유)이고 활성 라이프사이클 작업이 없을 때, `gitengine.Lease` 단일 커밋에서 대상 풀에만 `storageclass.kubernetes.io/is-default-class: "true"`, 나머지 모든 풀에 `"false"`를 기록한다.
   - Flux `kustomize-controller`가 `StorageClass`를 순차 적용하는 과도기(`infraSynced == false`)에 라이브 기본 풀이 일시적으로 `0`개 또는 `2`개일 수 있으므로, **`ark-control-plane`이 생성하는 모든 볼륨 PVC·골든 이미지 DataVolume·VM 부트 디스크는 빈 `""` 대신 `resolvedPool := nonEmpty(reqPool, gitDefaultPool)`을 계산해 명시적 `spec.storageClassName`을 항상 지정**한다.

### 3.4 타이머 분리형 인플라이트 해소 검증 승인 펜스 + 조회·커밋 분리 + 영구 툼스톤 기반 무강제 풀 드레인 (`DeleteStoragePool`)

1. **즉시 거부 조건 (`force` 전면 폐기 & 검증 가능 범위 게이트)**:
   - `DeleteStoragePoolRequest`에서 `force` 필드는 영구 예약 제거(`reserved 2; reserved "force";`)되었다.
   - (0) 3.2절 단계 `(0)`의 인플라이트 완료 판정 범위 미충족 또는 과거 불확정 PVC 쓰기 카운터 존재(`POOL_QUIESCENCE_VERIFICATION_UNSUPPORTED` / `APISERVER_PVC_WRITE_INDETERMINATE`), (1) `local-path` 시스템 보호 풀(`PROTECTED_SYSTEM_POOL`), (2) 현재 `default_pool == true`이거나 라이브 기본 어노테이션이 남아 있는 풀(`CANNOT_DELETE_DEFAULT_POOL`), (3) 전 네임스페이스 비캐시 조회에서 `spec.storageClassName == poolName`인 `Bound`·`Pending`·`Terminating` PVC 또는 진행 중 Ark 할당이 `1`개라도 있는 풀(`POOL_HAS_ACTIVE_PVCS`), (4) 소속 HCI 디스크 클레임이나 `CephCluster`가 남아 있는 풀은 드레인 진입을 즉시 거부한다.
2. **분리된 7단계 2단계 실측 `Quiesced` 드레인·검증·툼스톤 커밋 프로토콜 (`Active -> Draining -> Tombstoned`)**:
   ```text
   [Active]
      |-- (a) BeginDrainPool: draining=true, ssa:Ignore 커밋 (신규 Ark 할당 즉시 차단, deleteVerified=false)
      v
   [Draining: None -> Partial -> AllEnforced -> (WaitElapsed) -> ObserveFenceInFlightZero -> VerifyFenceQuiesced]
      |-- (b) 3.2절 VAP+Binding 설치 -> 전 APIServer 개별 DryRun 거부 확인(AllEnforced)
      |       -> [Pass 1] 전 서버 executing(create+patch)==0 확정(ObserveFenceInFlightZero)
      |       -> [Pass 2 별도 후속 조회] POST|PATCH|APPLY 누적 오류 무증가(0) & process_start_time 불변 재확인(VerifyFenceQuiesced)
      |     +-- 전파 실패 / 폴링 기한 만료 시 미해소 / Pass 2 불확정 오류 증가 / 프로세스 불연속 / 범위 상실 ---+
      v                                                                                                      |
   [Draining: Quiesced (전 APIServer 신규 POST/SSA PATCH 차단 + 미완료·불확정 쓰기 0건 2단계 실측 확정)]      |
      |-- (c) FenceLivePoolStorageClass: 인플라이트 Ark 할당 0건 확인 후 라이브 StorageClass 삭제            |
      |-- (d) 비캐시 쿼럼 List(PVC, ResourceVersion:"") 전수 검사 (Bound / Pending / Terminating)            |
      |     +-- 해소된 외부 Pending/Bound/Terminating PVC >= 1건 발견 -------------------------------------->+--> (e2) AbortDrainPool
      |     |   (미바인딩 외부 Pending PVC가 삭제·정리되면 VerifyZeroPVCsBeforeCommit 재검증 가능)                임시 VAP/Binding 삭제 +
      |     +-- VerifyZeroPVCsBeforeCommit (별도 전이: deleteVerified=true 확정)                                  Active(ssa:Override) 복원 +
      v                                                                                                           Flux StorageClass 자동 복구
   [Draining: deleteVerified=true (FenceQuiesced + ~pvcAdmittedInFlight + 라이브 SC 삭제 유지)]
      |-- (e1) CommitDeletePoolToGit (별도 전이):
      |        storage/infra/pools/<pool>.yaml 삭제 + storage/infra/tombstones/<pool>.yaml(영구 VAP+Binding) 원자 커밋
      v
   [Tombstoned: 영구 퇴역 (FenceQuiesced & ~pvcAdmittedInFlight 확정 · 동일 풀 이름 재사용 영구 금지)]
   ```
   - `FenceLivePoolStorageClass`, `VerifyZeroPVCsBeforeCommit`, `CommitDeletePoolToGit`은 단순 타이머 만료(`WaitElapsed`), 부분 전파(`Partial`), 또는 Pass 1 단독 관측(`InFlightZeroObserved`)이 아니라 오직 **Pass 1(`in_flight == 0`) 완료 후 별도 Pass 2 후속 조회까지 통과한 `fenceState == "Quiesced"`(`FenceQuiesced(p) /\ ~pvcAdmittedInFlight[p]`)**에 도달한 뒤에만 실행된다(`PoolDeleteVerifiedRequiresFence`, `NoPendingOrBoundPVCOnTombstonedPool`). 드레인 전이나 `Partial` 구간에 승인된 외부 `POST` 또는 Server-Side Apply `PATCH` 요청이 실행 중이거나 Pass 1과 Pass 2 전후에 타임아웃(`504`)/`5xx` 불확정 쓰기·프로세스 재시작으로 빠지면 `ObserveFenceInFlightZero` / `VerifyFenceQuiesced`가 거부하고 `AbortDrainPool`이 즉시 라이브 `StorageClass`를 복원한다(`SMUT-11`, `SMUT-13b`, `SMUT-13c`, `SMUT-14`, `SMUT-15b`, `SMUT-16b`, `SMUT-16c` 원천 차단).

---

## 4. Stage 2 상세 설계 — 노드 격리형 디스크 탐색, 하드웨어 고유 `stable_id` 클레임 & 라이브 재검증 HCI 확장

### 4.1 K8s 쓰기 권한 `0`개 디스크 프로브 (`ark-disk-probe` & `NodeDiskProbeService`)

`ark-os-image/bootstrap/stage-3-ark-core/ark-core.yaml`에 배포하는 `DaemonSet/ark-disk-probe`는 공용 `ConfigMap` 쓰기 방식을 배제하고 **노드별 암호학적 신원이 검증된 RPC 푸시 + 동기 라이브 질의**로 동작한다:

1. **최소 권한 컨테이너 & RBAC 바인딩 `0`개 (`PerNodeProbeIsolation`)**:
   - `ServiceAccount/ark-system/ark-disk-probe`에는 **어떠한 Kubernetes `Role`이나 `ClusterRole`도 바인딩하지 않는다**(K8s API 쓰기·열람 권한 `0`).
   - `automountServiceAccountToken: false`로 기본 토큰을 끄고, `audience: "ark-disk-probe"`(`expirationSeconds: 3600`)가 지정된 투영(Projected) ServiceAccount 토큰 볼륨과 내부 TLS CA 번들만 읽기 전용으로 마운트한다.
   - 컨테이너 보안 컨텍스트: `runAsNonRoot: true`, `runAsUser: 65532`, `runAsGroup: 65532`, `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`, `capabilities: {drop: ["ALL"]}`, `hostPID: false`, `hostNetwork: false`.
   - 호스트 읽기 전용 마운트(원시 `/dev/sdX` 블록 디바이스 노드 및 호스트 `/var` 파일 트리는 절대 마운트하지 않음): `/sys` → `/host/sys:ro`, `/run/udev/data` → `/host/udev:ro`, `/dev/disk` → `/host/dev-disk:ro`, `/proc/1/mountinfo`(`type: File`) → `/host/mountinfo:ro`. 4개 호스트 마운트 모두 `readOnly: true`, `mountPropagation: None`, `recursiveReadOnly: Enabled`를 강제해 하위 마운트 쓰기를 원천 차단한다. 또한 기본 Talos `v1.9.5` `baseline` PSA가 읽기 전용 `hostPath` 볼륨을 거부하지 않도록 `Namespace/ark-system`에 `pod-security.kubernetes.io/enforce: privileged`(`audit`/`warn: baseline`, `kustomize.toolkit.fluxcd.io/prune: disabled`)를 선언하고, 비루트 `65532` 컨테이너 보안 컨텍스트는 `dagverify`로 강제한다.
2. **`NodeDiskProbeService.ReportNodeDisks` 노드 귀속 검증**:
   - 프로브 파드가 `15s` 주기 및 디바이스 변화 감지 시 `ReportNodeDisks`를 호출하면, `ark-control-plane`은 `authentication.k8s.io/v1` **`TokenReview`(`audiences: ["ark-disk-probe"]`)**로 토큰을 검증한 뒤 `extra["authentication.kubernetes.io/pod-name"]` 및 `pod-uid`를 추출하여 `ark-system` 파드 객체의 **`pod.UID == tokenPodUID`**, `pod.Spec.ServiceAccountName == "ark-disk-probe"`, `pod.DeletionTimestamp == nil`, **`pod.Spec.NodeName == req.NodeName`**을 대조한다. 타 노드 이름을 사칭한 보고서는 즉시 `PERMISSION_DENIED`로 거부된다(`SMUT-6`).
3. **`NodeDiskProbeService.ProbeNodeDisks` 동기 라이브 재검증**:
   - 각 `ark-disk-probe` 파드는 내부 mTLS/투영 토큰(`audience: "ark-disk-probe-query"`, `system:serviceaccount:ark-system:ark-control-plane` 전용) 리스너에서 `ProbeNodeDisks`만 노출하며, 호출 즉시 `/host/sys`, `/host/udev`, `/host/dev-disk`, `/host/mountinfo`(`--mountinfo-path=/host/mountinfo`, 호스트 `/proc/1/mountinfo` 읽기 전용 바인드)를 캐시 없이 실시간 재스캔해 반환한다.

### 4.2 하드웨어 고유 `stable_id` 전용 강제(`bus_path`/`by-path` 폴백 전면 금지), 4중 `OS_PROTECTED` 잠금 & 동일 슬롯·동일 용량 교체 방어

1. **`DISK_CLASSIFICATION_OS_PROTECTED` 4중 잠금 (`OSDiskNeverClaimedOrMutated`)**:
   - (a) `/host/mountinfo`(호스트 `/proc/1/mountinfo`)에서 `/var`(`EPHEMERAL`) 또는 `/system/state`를 뒷받침하는 `major:minor`의 부모 디스크,
   - (b) `/host/dev-disk/by-partlabel/{EFI,BIOS,BOOT,META,STATE,EPHEMERAL,CIDATA}` 또는 `by-label/{EFI,BOOT,STATE,EPHEMERAL,CIDATA}`의 부모 디스크,
   - (c) `/sys/block/<dev>/ro == "1"` 또는 `size_bytes < 1 GiB`,
   - (d) 노드의 유일한 물리 디스크(`len(nodePhysicalDisks) <= 1`).
2. **하드웨어 고유 `stable_id` 전용 강제 및 `bus_path` / `/dev/disk/by-path` 폴백 전면 금지 (`NoSlotPathSelectorClaim`, `ForeignOrSwappedDiskNeverWiped`)**:
   - `NodeDisk.bus_path` 및 `/dev/disk/by-path/...` 링크는 물리 매체가 아니라 PCIe/SCSI/ATA 슬롯 주소이므로, 클레임 후 동일 슬롯에 동일 용량(`size_bytes`)의 다른 디스크를 교체 장착하면 그대로 일치한다. 따라서 **`NodeDisk.bus_path`와 `/dev/disk/by-path/...`는 웹 콘솔 UI 슬롯 위치 진단 표시용(Display-Only Diagnostics)으로만 제한**하며 절대 `stable_id`, 클레임 키, Talos CEL, Rook-Ceph 디바이스 경로에 사용하지 않는다.
   - 유효한 `stable_id`는 동일 노드 내 모든 물리 디스크 간 유일성이 검증된 아래 2종 하드웨어 식별자뿐이다(파티션 `-partN` 제외):
     1. **우선순위 `(1)` — 하드웨어 WWN / NVMe EUI-64 / NGUID**: `/dev/disk/by-id/wwn-*`, `/dev/disk/by-id/nvme-eui.*`, `/dev/disk/by-id/nvme-uuid.*` (`0000...` 더미 값 제외, 노드 내 중복 `0`건).
     2. **우선순위 `(2)` — 노드 내 비중복 하드웨어 벤더+모델+시리얼**: `/dev/disk/by-id/<bus>-<model>_<serial>` (비공백·비플레이스홀더 시리얼 필수; 동일 노드 내 2개 이상의 디스크가 같은 시리얼을 공유하면 양쪽 모두 `stable_id = ""` 처리).
   - `(1)`·`(2)`가 모두 없는 디스크는 `bus_path`가 있더라도 **`stable_id = ""`로 보고**하고 프로비저닝 요청 시 **`FAILED_PRECONDITION: DISK_STABLE_ID_UNAVAILABLE`**로 거부한다(`SMUT-2b`). 요청 `stable_id`에 `by-path`/`bus_path`가 포함되거나 정규화된 `/dev/disk/by-id/<verified-hw-id>` 형식이 아니면 **`INVALID_ARGUMENT: DISK_BY_PATH_FORBIDDEN`**으로 즉시 거부한다.
3. **적용 직전 동기 라이브 재검증 (`ProbeNodeDisks` Fail-Closed) 및 사후 교체 안전 강등(`DEGRADED`)**:
   - 신규 `Absent` HCI 풀을 동반 생성할 때는 먼저 `ProbeNodeDisks`(타임아웃 `3s`)로 `FREE_RAW` + 고유 `stable_id` 디스크 존재를 확인한 뒤 3.3절 사전 펜스 예약(`BeginCreateHciPool` → `Quiesced` → `VerifyZeroOrphanPVCsForCreate`)을 수행하고, 커밋 직전 다시 `ProbeNodeDisks`(및 활성 시 Talos `Disks` API)로 디스크 신원·용량 불변을 재검증한다(미응답 시 `UNAVAILABLE: DISK_VERIFICATION_UNAVAILABLE`, 변경 시 `ABORTED: DISK_IDENTITY_CHANGED` 및 `AbortCreatePool`).

### 4.3 OS 재설치 없는 라이브 HCI 프로비저닝 실행 규격 (Longhorn vs Rook-Ceph)

```mermaid
flowchart LR
    REQ["ProvisionNodeDisk<br/>(node, by-id stable_id, expected_size_bytes)<br/>by-path / bus_path 전면 거부"] --> VERIFY["동기 라이브 재검증<br/>NodeDiskProbeService.ProbeNodeDisks<br/>(+ 신규 풀이면 3.3절 사전 펜스 예약)"]
    VERIFY -->|"미응답 / 고유 HW ID 부재 / 고아 PVC"| REJ["Fail-Closed 거부<br/>DISK_STABLE_ID_UNAVAILABLE /<br/>DISK_VERIFICATION_UNAVAILABLE /<br/>POOL_NAME_HAS_ORPHAN_PVCS"]
    VERIFY -->|"고유 WWN/시리얼 & FREE_RAW & 0 고아 PVC"| CHOICE{"HCI 타겟"}
    CHOICE -->|"Local-Path / Longhorn"| TALOS{"클러스터 내<br/>Talos API 설정?"}
    TALOS -->|"예 (v0.4.0 기본)"| AUTO["Talos ApplyConfiguration(NO_REBOOT)<br/>UserVolumeConfig(!system_disk + wwid/serial + size)<br/>-> /var/mnt/ark-<id8> XFS 마운트"]
    TALOS -->|"아니오 (기존 v0.3.2)"| GUIDE["고유 wwid/serial 전용 CEL 패치 반환<br/>(AWAITING_TALOS_MOUNT, bus_path 금지)<br/>교체 시 매칭 0건 무해 실패 + DEGRADED"]
    AUTO --> LH["state.git 커밋 + 라이브 SC 확인 후 예약 펜스 해제"]
    GUIDE --> LH
    CHOICE -->|"Rook-Ceph OSD"| CEPH["Talos 패치 불필요 (Raw 유지)<br/>CephCluster devices[].name: /dev/disk/by-id/<wwn-or-serial><br/>교체 시 외부 디스크 무접촉 + DEGRADED"]
```

1. **Local-Path / Longhorn 하드웨어 고유 ID 전용 CEL 라이브 포맷·마운트 (`HCI_PROVISION_TARGET_LOCAL_PATH | LONGHORN`)**:
   - 볼륨명과 마운트 경로는 고유 하드웨어 `stable_id` 해시 접미사 `/var/mnt/ark-<id8>`(`id8 = sha256(stable_id)[:8]`)을 사용하며, Talos `v1.9.5` `UserVolumeConfig` `diskSelector.match`에는 **오직 `disk.wwid` 또는 검증된 노드 유일 `disk.serial` + `disk.size`만 방출**한다(`disk.bus_path`·`disk.dev_path` 방출 전면 금지):
     ```yaml
     machine:
       kernel:
         modules:
           - name: iscsi_tcp
           - name: configfs
       kubelet:
         extraMounts:
           - destination: /var/mnt/ark-7c91e4a2
             type: bind
             source: /var/mnt/ark-7c91e4a2
             options:
               - bind
               - rshared
               - rw
     ---
     apiVersion: v1alpha1
     kind: UserVolumeConfig
     name: ark-7c91e4a2
     provisioning:
       diskSelector:
         match: '!system_disk && !disk.readonly && disk.wwid == "naa.5000c500a1b2c3d4" && disk.size == 107374182400u'
       filesystem:
         type: xfs
     ```
   - `v0.4.0` 설치 이미지(`ark-os-image/talos/*.yaml` & `pkg/installer/talos.go`)는 `iscsi_tcp`, `configfs`, `/var/lib/longhorn` 및 `/var/mnt`(`bind, rshared, rw`) `extraMounts`, 그리고 `ark-system/ark-control-plane` 전용 `kubernetesTalosAPIAccess`를 기본 탑재한다(`--request-timeout`은 HTTP 클라이언트 응답 상한일 뿐 `etcd` 쓰기 완료 판정 근거로 사용하지 않는다).
2. **Rook-Ceph 하드웨어 고유 `/dev/disk/by-id` 전용 Raw OSD 확장 (`HCI_PROVISION_TARGET_ROOK_CEPH`)**:
   - `storage/clusters/rook-ceph-cluster.yaml`(`CephCluster/rook-ceph/rook-ceph`)은 `useAllNodes: false`, `useAllDevices: false`를 고정하고 `devices[].name`에 **오직 `/dev/disk/by-id/<wwn-or-unique-serial>` 전체 경로만 기록**한다:
     ```yaml
     storage:
       useAllNodes: false
       useAllDevices: false
       nodes:
         - name: ark-lab-01
           devices:
             - name: /dev/disk/by-id/wwn-0x5000c500a1b2c3d4
     ```
   - 클레임 후 OSD Prepare 전에 동일 슬롯 디스크가 동일 용량 외부 디스크로 교체되더라도 `/dev/disk/by-id/<claimed-hw-id>`가 부재하므로 외부 디스크는 100% 무접촉 보존되고 클레임은 `DISK_CLAIM_PHASE_DEGRADED`로 전환된다(`SMUT-1`).
   - 단일 노드 랩(`storageNodes < 3`: `mon=1, mgr=1, failureDomain=osd, size=1`)과 3+ 노드 HA(`storageNodes >= 3`: `mon=3, mgr=2, failureDomain=host, size=3`) 복제본 프로필을 자동 분기한다(`CephTopologyProfileSafety`).

---

## 5. 최소 권한 RBAC 명세 (`deploy/k8s/rbac.yaml`, `ark-core.yaml`) — 클러스터 와일드카드 `0`건

> [!WARNING]
> 클러스터 전역 와일드카드(`*`), 전체 네임스페이스 임의 `secrets` 열람, `kube-system` 내 `secrets`/`pods/exec`/`pods/log` 접근, 그리고 `SA/ark-disk-probe`의 어떠한 Kubernetes RBAC 바인딩도 절대 부여하지 않는다. 다중 `kube-apiserver` 엔드포인트 열거와 정적 파드 무재시작 대조 권한은 각각 **`default` 네임스페이스 전용 `Role`**과 **`kube-system` 네임스페이스 읽기 전용 `Role`**로 격리하고, 인플라이트 PVC `CREATE` 해소 실측에는 Stage 3 정적 APF(`FlowSchema/ark-pvc-create`) 읽기 전용 조회와 `/metrics` 읽기 전용 `get`만 부여한다.

### 5.1 다중 APIServer 펜스·인플라이트 쓰기 해소 실측용 정적 APF 및 네임스페이스 한정 `Role` 매니페스트

```yaml
apiVersion: flowcontrol.apiserver.k8s.io/v1
kind: PriorityLevelConfiguration
metadata:
  name: ark-pvc-create
  labels:
    ark.cloudos.io/managed: "true"
spec:
  type: Limited
  limited:
    nominalConcurrencyShares: 10
    lendablePercent: 0
    limitResponse:
      type: Queue
      queuing:
        queues: 16
        handSize: 4
        queueLengthLimit: 64
---
apiVersion: flowcontrol.apiserver.k8s.io/v1
kind: FlowSchema
metadata:
  name: ark-pvc-create
  labels:
    ark.cloudos.io/managed: "true"
spec:
  matchingPrecedence: 3
  priorityLevelConfiguration:
    name: ark-pvc-create
  distinguisherMethod:
    type: ByUser
  rules:
    - subjects:
        - kind: Group
          group:
            name: "system:authenticated"
        - kind: Group
          group:
            name: "system:unauthenticated"
      resourceRules:
        - verbs: ["create", "patch"]
          apiGroups: [""]
          resources: ["persistentvolumeclaims"]
          namespaces: ["*"]
          clusterScope: false
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: ark-kubernetes-endpoint-reader
  namespace: default
rules:
  - apiGroups: ["discovery.k8s.io"]
    resources: ["endpointslices"]
    verbs: ["get", "list"]
  - apiGroups: [""]
    resources: ["endpoints"]
    resourceNames: ["kubernetes"]
    verbs: ["get"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: ark-kubernetes-endpoint-reader
  namespace: default
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: ark-kubernetes-endpoint-reader
subjects:
  - kind: ServiceAccount
    name: ark-control-plane
    namespace: ark-system
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: ark-apiserver-pod-reader
  namespace: kube-system
rules:
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["get", "list"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: ark-apiserver-pod-reader
  namespace: kube-system
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: ark-apiserver-pod-reader
subjects:
  - kind: ServiceAccount
    name: ark-control-plane
    namespace: ark-system
```

### 5.2 Part B 전체 최소 권한 RBAC 매트릭스

| 주체 (`ServiceAccount`) | 스코프 / 바인딩 | API Group & Resources | Verbs (`resourceNames` / 조건 제한) | 용도 |
| :--- | :--- | :--- | :--- | :--- |
| `SA/ark-system/ark-disk-probe` | **RBAC 바인딩 없음 (`0`개)** | 없음 *(투영 토큰 `aud: ark-disk-probe`만 마운트)* | 없음 *(K8s API 쓰기·열람 권한 `0`)* | 호스트 읽기 전용 스캔 후 `NodeDiskProbeService.ReportNodeDisks` 호출 |
| `SA/ark-system/ark-control-plane` | `Role/default/ark-kubernetes-endpoint-reader` | `discovery.k8s.io`: `endpointslices`<br>`""`: `endpoints` | `endpointslices`: `get, list` (`kubernetes.io/service-name=kubernetes` 필터)<br>`endpoints`: `get` on `resourceNames: ["kubernetes"]` | 모든 `kube-apiserver` 엔드포인트 IP:Port 비캐시 열거 및 개별 직접 `DryRun` 프로브 대상 확정 |
| `SA/ark-system/ark-control-plane` | `Role/kube-system/ark-apiserver-pod-reader` | `""`: `pods` | `get, list` *(`secrets`, `pods/log`, `pods/exec`, 쓰기 동사 `0`개)* | `kube-apiserver` 정적 미러 파드 1:1 노드 대조 및 무재시작(`UID`/`RestartCount`) 베이스라인 검증 |
| `SA/ark-system/ark-control-plane` | `ClusterRole/ark-control-plane` | `flowcontrol.apiserver.k8s.io`: `flowschemas`, `prioritylevelconfigurations`<br>`nonResourceURLs`: `["/metrics"]` | 리소스: `get, list, watch` *(읽기 전용)*<br>`/metrics`: `get` *(읽기 전용)* | `FlowSchema/ark-pvc-create`(`verbs: ["create", "patch"]`) 활성 확인 및 2단계 분리 `/metrics` 조회(Pass 1 `executing==0` → Pass 2 `POST|PATCH|APPLY` 누적 불확정 카운터 무증가·`process_start_time_seconds` 불변) |
| `SA/ark-system/ark-control-plane` | `ClusterRole/ark-control-plane` | `""`: `nodes` | `get, list, watch` *(읽기 전용; 와일드카드 `*` 금지)* | 컨트롤 플레인 `Ready` 노드 집합과 `kube-apiserver` 엔드포인트/파드 1:1 교차 대조 및 HCI 토폴로지 판별 |
| `SA/ark-system/ark-control-plane` | `ClusterRole/ark-control-plane` | `authentication.k8s.io`: `tokenreviews` | `create` | `ark-disk-probe` 투영 토큰 검증 |
| `SA/ark-system/ark-control-plane` | `Role/ark-system/ark-probe-pod-verifier` | `""`: `pods` | `get, list, watch` | `pod.UID` 및 `pod.Spec.NodeName == req.NodeName` 귀속 검증 |
| `SA/ark-system/ark-control-plane` | `ClusterRole/ark-control-plane` | `admissionregistration.k8s.io`: `validatingadmissionpolicies`, `validatingadmissionpolicybindings` | `get, list, watch, create, update, patch, delete` *(서버 코드 및 `pkg/dagverify`에서 `ark-pvc-fence-*` 접두사로 엄격 제한)* | 신규 풀 사전 예약 펜스 설치·해제, 풀 드레인 차단 펜스 및 영구 툼스톤 감시 |
| `SA/ark-system/ark-control-plane` | `ClusterRole/ark-control-plane` | `storage.k8s.io`: `storageclasses`<br>`storage.k8s.io`: `csidrivers`, `volumeattachments`<br>`""`: `persistentvolumeclaims` | `storageclasses`: `get, list, watch, create, update, patch, delete`<br>나머지: `get, list, watch` | 라이브 `StorageClass` 확인/펜스 삭제 및 전 네임스페이스 비캐시 쿼럼 PVC(`Bound`·`Pending`·`Terminating`) `0`건 검증 |
| `SA/ark-system/ark-control-plane` | `ClusterRole/ark-control-plane` | `helm.toolkit.fluxcd.io`: `helmreleases`<br>`ceph.rook.io`: `cephclusters`, `cephblockpools`<br>`longhorn.io`: `nodes` | `get, list, watch` *(+ 마이그레이션용 각 CSI NS `Role` `patch`)* | CSI 어댑터 및 HCI 클러스터 상태 실시간 감시 |
| `SA/ark-system/ark-control-plane` | `Role/ark-images/ark-images-manager` | `""`: `persistentvolumeclaims` *(Part A 공유)* | `create, patch` *(합성 PVC `DryRun: ["All"]` 전용, `etcd` 쓰기 `0`건)* | 각 `kube-apiserver` 엔드포인트별 `ark-pvc-fence-<pool>` `403 Forbidden` 강제 여부 실측 프로브 |
| `SA/ark-system/ark-control-plane` | `Role/flux-system/ark-flux-kustomization-reader` | `kustomize.toolkit.fluxcd.io`: `kustomizations` | `get, list, watch`; `patch` on `resourceNames: ["ark-tenants", "ark-storage-infra", "ark-storage-clusters"]` | 스토리지 Git 커밋 즉시 재조정 (`ark-static-infra` 제외) |
| `SA/ark-system/ark-control-plane` | `Role/democratic-csi/ark-democratic-csi-secrets` | `""`: `secrets` | `get, create, update, patch, delete` | iSCSI 드라이버 설정 시크릿 격리 저장 |

---

## 6. `everystate@0.4.6` TLA+ 정형 검증 결과 (`StorageDay2`)

실행 환경: `everystate@0.4.6` (Rust 멀티워커 BFS 엔진, `-workers auto`, 목표 `< 2,000,000` 고유 상태 한도 내에서 전수 도달 상태 탐색 완료).

### 6.1 모델 검증 요약표 (`Exit 0` + `conform` 7종 `Exit 0` + 고정 음성 변이 `17 / 17` 및 확장 변이 `23 / 23` `Exit 12`)

| 명세 파일 | 검증 불변식 수 | 생성 상태 수 (Transitions) | 고유 상태 수 (Distinct States) | 탐색 깊이 (Depth) | 소요 시간 | 종료 코드 | `conform` 트레이스 검증 |
| :--- | :---: | ---: | ---: | :---: | :---: | :---: | :--- |
| **[StorageDay2.tla](../specs/tla/StorageDay2.tla)** ([.cfg](../specs/tla/StorageDay2.cfg)) | **16개** | `13,578,714` | **`1,887,687`** | `54` | `43s` | **`0` (PASS)** | 7종 전체 Exit `0` (`34, 28, 29, 33, 25, 35, 43` obs) |

### 6.2 `conform` 트레이스 7종 커버리지

1. [storage_01_stage1_nfs_default_switch_and_resync.ndjson](../specs/tla/traces/storage_01_stage1_nfs_default_switch_and_resync.ndjson) (`34` obs): 사전 펜스 예약·전 APIServer `AllEnforced`·2단계 분리 관측(`ObserveFenceInFlightZero` → `VerifyFenceQuiesced`) 기반 `nfs-nas` 생성 및 라이브 `StorageClass` 확인 후 펜스 해제 → 비원자 기본 풀 전환 과도기 명시적 `storageClassName` 할당 → 24h Stage 1 부트스트랩 재조정 무간섭 → 타이머 만료(`ExpireFenceWaitTimer`) 후 2단계 `ObserveFenceInFlightZero` → `VerifyFenceQuiesced` 검증 드레인 및 영구 `Tombstoned`.
2. [storage_02_hci_longhorn_and_single_node_ceph.ndjson](../specs/tla/traces/storage_02_hci_longhorn_and_single_node_ceph.ndjson) (`28` obs): 슬롯 핫스왑 캐시 불일치 상황의 실시간 `ProbeNodeDisks` 재검증 → 2단계 실측 사전 펜스 기반 `longhorn-rwx`(가이드 Talos `HwById` 마운트) 및 단일 노드 `ceph-rbd`(`replica=1`) 프로비저닝.
3. [storage_03_ha_auto_talos_and_ceph_rep3.ndjson](../specs/tla/traces/storage_03_ha_auto_talos_and_ceph_rep3.ndjson) (`29` obs): 프로브 오프라인 및 `quiescenceVerifiable=false` 범위 게이트 Fail-Closed 복구 → HA 클러스터 자동 Talos 마운트 및 `ceph-rbd`(`replica=3`) 활성화 → 객체별 비원자 기본 풀 전환(`2`개 기본 풀 과도기) 후 단일 기본 풀 수렴.
4. [storage_04_drain_pending_pvc_race_abort_and_tombstone.ndjson](../specs/tla/traces/storage_04_drain_pending_pvc_race_abort_and_tombstone.ndjson) (`33` obs): Server-Side Apply `PATCH`(`ApplyPatch`) 기반 고아 PVC 정리 및 `Partial` 전파 중 미펜스 APIServer로 유입된 인플라이트 SSA `PATCH` 요청(`ExecutingPatch`)이 미해소된 채 폴링 타이머가 만료(`ExpireFenceWaitTimer` → `WaitElapsed`)될 때 Pass 1(`ObserveFenceInFlightZero`) 진입을 차단하고 `AbortDrainPool`로 즉시 롤백 → 지연 저장된 PVC 정리 후 2단계 `ObserveFenceInFlightZero` → `VerifyFenceQuiesced` 재드레인 영구 `Tombstoned` 및 CSI 백엔드 안전 비활성화.
5. [storage_05_same_slot_same_size_swap_blocks_wipe.ndjson](../specs/tla/traces/storage_05_same_slot_same_size_swap_blocks_wipe.ndjson) (`25` obs): Ceph 클레임 직후 동일 슬롯(`sdb`)·동일 용량(`100 GiB`) 외부 디스크(`id_foreign`) 핫스왑 → `id_foreign` 무접촉 `ForeignData` 보존 및 클레임 `Degraded` 강등.
6. [storage_06_create_pool_prefence_orphan_abort_and_live_sc_release.ndjson](../specs/tla/traces/storage_06_create_pool_prefence_orphan_abort_and_live_sc_release.ndjson) (`35` obs, **#21 r1 #1 & #21 r2 #1/#2**): 신규 풀 `Creating` 중 사전 승인된 SSA `PATCH`(`ApplyPatch`) 요청이 API 타임아웃(`TimedOutIndeterminatePatch`)으로 빠져 Pass 1(`ObserveFenceInFlightZero`)은 통과하더라도 별도 후속 Pass 2(`VerifyFenceQuiesced`)가 차단되어 `AbortCreateNfsPool` Fail-Closed 중단 후 지연 `etcd` 커밋(`PersistAdmittedPVC`) 안전 흡수 → Pass 1 이후 `kube-apiserver` 재시작(`RestartApiServerResetCounters`, 카운터 `0` 초기화 + `process_start_time_seconds` 불연속) 발생 시 Pass 2 차단 및 `AbortCreateNfsPool` → 재시도 시 확정 사전 거부(`FailAdmittedPVC`) 후 2단계 `ObserveFenceInFlightZero` → `VerifyFenceQuiesced` 통과 및 라이브 `StorageClass/nfs-nas` 확인 후 `ReleaseCreateFenceAfterLiveSC` 해제.
7. [storage_07_drain_prefence_inflight_persist_abort_and_quiesced_tombstone.ndjson](../specs/tla/traces/storage_07_drain_prefence_inflight_persist_abort_and_quiesced_tombstone.ndjson) (`43` obs, **#21 r1 #1/#2 & #21 r2 #1/#2**): `BeginDrainPool` 직전 승인된 SSA `PATCH`(`ApplyPatch`) 및 `POST`(`CreatePost`) 인플라이트 요청이 타임아웃(`TimedOutIndeterminatePatch`/`TimedOutIndeterminatePost`)되어 Pass 1(`ObserveFenceInFlightZero`)에서 `in_flight == 0`이 관측된 뒤에도 별도 Pass 2 후속 조회가 누적 오류 증가를 잡아 `AbortDrainPool` Fail-Closed 복원 → 지연 커밋(`PersistAdmittedPVC`) 정상 바인딩 및 불확정 드롭(`ResolveDroppedIndeterminatePVC`) 복구 → 확정 사전 거부(`FailAdmittedPVC`) 후 2단계 `ObserveFenceInFlightZero` → `VerifyFenceQuiesced` 통과 및 영구 `Tombstoned`(`FenceQuiesced /\ ~pvcAdmittedInFlight`).

### 6.3 음성 변이(Negative Mutation) 버그 검출 증명 (`23 / 23` 전량 Exit `12`, [storage_day2.mjs](../scripts/tla/checks/storage_day2.mjs) `17`종 영구 고정)

| 변이 ID (`*` = `storage_day2.mjs` 고정) | 주입한 결함 (Plumb Review `#19` r1·r2·r3 및 `#21` r1·r2 지적 전량 고정) | 검출된 위반 불변식 | 반례 상태 수 | 종료 코드 |
| :--- | :--- | :--- | :---: | :---: |
| **`SMUT-1*`** (r2 #1a) | Rook-Ceph `ReconcileStorageClusters`에 `SlotByPath`(`by-path`) 폴백 허용 + 클레임 후 동일 슬롯·동일 용량(`100 GiB`) 외부 디스크 핫스왑 | `ForeignOrSwappedDiskNeverWiped` | `13` | **`12`** |
| **`SMUT-2*`** (r2 #1b) | 가이드 Talos 마운트(`CompleteGuidedTalosMount`) CEL에 `SlotByPath`(`bus_path`) 폴백 허용 + 패치 발급 후 동일 슬롯·동일 용량(`100 GiB`) 교체 | `ForeignOrSwappedDiskNeverWiped` | `12` | **`12`** |
| **`SMUT-2b*`** (r2 #1c) | 고유 하드웨어 WWN/시리얼 없이 `bus_path`만 가진 동일 용량(`100 GiB`) 디스크(`id_nostable`) 프로비저닝 허용 | `ForeignOrSwappedDiskNeverWiped` | `8` | **`12`** |
| **`SMUT-3*`** (r2 #2a) | `AdmitExternalPVC`에서 승인 펜스(`~FenceEnforcedEverywhere`) 가드 제거 → 최종 조회와 Git 삭제 커밋 사이 외부 PVC 유입 | `NoPendingOrBoundPVCOnTombstonedPool` | `9` | **`12`** |
| **`SMUT-4a*`** (r2 #2b-1) | `CommitDeletePoolToGit`에서 영구 `ValidatingAdmissionPolicy` 툼스톤 펜스 유지 누락 (`fenceState' = "None"`) | `NoPendingOrBoundPVCOnTombstonedPool` | `18` | **`12`** |
| **`SMUT-4b*`** (r2 #2b-2) | `VerifyZeroOrphanPVCsForCreate`에서 고아 `Pending` PVC `0`건 검사(`~pvcPending[p]`) 누락 → 기존 고아 PVC를 신규 풀에 편입 | `NoPendingOrBoundPVCOnTombstonedPool` | `10` | **`12`** |
| **`SMUT-11*`** (r2 #2c · **#21 r1 #2**) | 실측 `FenceQuiesced` 및 라이브 `StorageClass` 펜스 없이 `Partial`(`FenceInstalled`) 상태만으로 `VerifyZeroPVCsBeforeCommit` 조기 승인 | `PoolDeleteVerifiedRequiresFence` | `13` | **`12`** |
| **`SMUT-12*`** (r3 #1) | 신규 풀 사전 예약 펜스(`Creating` + `CreateFenceReadyForFinalCheck`) 없이 `Absent` 상태에서 빈 목록 확인(`VerifyZeroOrphanPVCsForCreate`) → 외부 PVC 승인(`AdmitExternalPVC`) → `CommitCreateNfsPoolToGit` 생성 | `NoPendingOrBoundPVCOnTombstonedPool` | `4` | **`12`** |
| **`SMUT-13a*`** (**#21 r1 #1 신규 풀 타이머**) | 승인 펜스(`AllEnforced`)는 유지한 채 **신규 풀 생성(`Creating`) 경로**에서 대기 타이머 만료(`WaitElapsed`)만으로 인플라이트 쓰기가 끝났다고 가정하여 `Quiesced` 전이 | `NoPendingOrBoundPVCOnTombstonedPool` | `9` | **`12`** |
| **`SMUT-13b*`** (**#21 r1 #1/#2 삭제 타이머**) | 승인 펜스(`AllEnforced`)는 유지한 채 **풀 삭제(`Draining`) 경로**에서 대기 타이머 만료(`WaitElapsed`)만으로 인플라이트 쓰기가 끝났다고 가정하여 `Quiesced` 전이 | `PoolDeleteVerifiedRequiresFence` | `18` | **`12`** |
| **`SMUT-13c*`** (**#21 r1 #1 `etcd` 불확정 쓰기**) | Pass 1 `in_flight == 0`(`InFlightZeroObserved`) 이후 Pass 2에서 타임아웃 불확정 `etcd` 쓰기 카운터(`~ApiServerPvcWriteIndeterminate`) 검사를 생략 | `NoPendingOrBoundPVCOnTombstonedPool` | `10` | **`12`** |
| **`SMUT-14*`** (r3 #2b · **#21 r1 #2**) | 일부 `kube-apiserver`만 펜스가 반영된 `Partial` 상태(`~pvcAdmittedInFlight` 충족)를 최종 삭제 검증 통과로 오인 | `PoolDeleteVerifiedRequiresFence` | `14` | **`12`** |
| **`SMUT-15a*`** (**#21 r2 #1 신규 풀 SSA `PATCH` 누락**) | **신규 풀 생성(`Creating`) 경로**에서 `create` 전용 APF 및 `POST` 전용 오류 카운터만 관측하여 펜스 전 승인된 Server-Side Apply `PATCH` PVC 생성 요청을 놓친 채 빈 목록 확인 및 커밋 | `NoPendingOrBoundPVCOnTombstonedPool` | **`9`** | **`12`** |
| **`SMUT-15b*`** (**#21 r2 #1 풀 삭제 SSA `PATCH` 누락**) | **풀 삭제(`Draining`) 경로**에서 `create` 전용 APF 및 `POST` 전용 오류 카운터만 관측하여 펜스 전 승인된 Server-Side Apply `PATCH` PVC 생성 요청이 실행 중임에도 삭제 검증 통과 | `PoolDeleteVerifiedRequiresFence` | **`18`** | **`12`** |
| **`SMUT-16a*`** (**#21 r2 #2 신규 풀 단일 `Gather` 찢김**) | **신규 풀 생성(`Creating`) 경로**에서 단일 `/metrics` `Gather()`가 오류 카운터 `0`을 먼저 읽고, **두 수집 사이에** 인플라이트 요청이 타임아웃되어 실행 좌석을 반환한 뒤 실행 수 `0`을 읽어 `Quiesced` 오판 | `NoPendingOrBoundPVCOnTombstonedPool` | **`10`** | **`12`** |
| **`SMUT-16b*`** (**#21 r2 #2 풀 삭제 단일 `Gather` 찢김**) | **풀 삭제(`Draining`) 경로**에서 단일 `/metrics` `Gather()`가 오류 카운터 `0`을 먼저 읽고, **두 수집 사이에** 인플라이트 요청이 타임아웃되어 실행 좌석을 반환한 뒤 실행 수 `0`을 읽어 삭제 검증 통과 | `PoolDeleteVerifiedRequiresFence` | **`19`** | **`12`** |
| **`SMUT-16c*`** (**#21 r2 #2 후속 조회 프로세스 연속성 생략**) | Pass 1 `in_flight == 0` 확인 후 Pass 2 후속 조회에서 `process_start_time_seconds` 연속성(`quiescenceVerifiable`) 검사를 생략하여 재시작으로 초기화된 `0` 카운터를 신뢰 | `NoPendingOrBoundPVCOnTombstonedPool` | **`11`** | **`12`** |
| `SMUT-5` (r1 #1) | 활성 PVC 존재 여부를 무시하고 `DisableBackend` 실행 허용 | `ActivePVCsBlockDeleteAndSuspend` | `12` | **`12`** |
| `SMUT-6` (r1 #2) | `ReportNodeDisks`에서 `podNode = targetNode` 노드 귀속 검증 제거 | `PerNodeProbeIsolation` | `2` | **`12`** |
| `SMUT-7` (r1 #6) | `StartArkAllocation`이 명시적 클래스 대신 빈 기본값(`"EmptyDefault"`) 방출 | `NewArkPVCsAlwaysExplicitClass` | `2` | **`12`** |
| `SMUT-8` | `ReconcileStage1Bootstrap`에서 `IfNotPresent` 가드 제거 (24h Stage 1 재조정이 Day-2 기본 풀 덮어씀) | `LiveDefaultConvergedWhenSynced` | `13` | **`12`** |
| `SMUT-9` | `ReconcileStorageClusters`에서 `crdInstalled["rook-ceph"]` 선행 조건 제거 | `CephClusterNeverAppliesBeforeCRD` | `10` | **`12`** |
| `SMUT-10` (r2 #1d) | `state.git` 디스크 클레임에 `"HwById"` 대신 `"SlotByPath"` 셀렉터 기록 | `NoSlotPathSelectorClaim` | `7` | **`12`** |

### 6.4 재현 명령어
```bash
cd specs/tla
bunx everystate@0.4.6 -workers auto -config StorageDay2.cfg StorageDay2.tla
for tr in traces/storage_*.ndjson; do bunx everystate@0.4.6 conform -trace "$tr" StorageDay2.tla; done
node ../../scripts/tla/checks/storage_day2.mjs --traces-dir ./traces --tla-dir .
```

---

## 7. Part B 저장소별 구현 계획 (`1 Task = 1 PR`) 및 실클러스터 E2E 게이트

1. **`ark-planning` Split PR B (본 문서 · `StorageDay2` TLA+ 스위트 · 고정 변이 17종 · 머지 완료된 `#20` `image-lifecycle` 정합성 유지)**:
   - `docs/phase6-day2-storage.md`, `specs/tla/StorageDay2.{tla,cfg}`, `specs/tla/traces/storage_01..07.ndjson`(`7`종 파일명 불변 유지), `scripts/tla/checks/storage_day2.mjs`(`SMUT-1`, `SMUT-2`, `SMUT-2b`, `SMUT-3`, `SMUT-4a`, `SMUT-4b`, `SMUT-11`, `SMUT-12`, `SMUT-13a..c`, `SMUT-14`, `SMUT-15a..b`, `SMUT-16a..c` — 총 `17`종 고정), `specs/tla/manifest.json` 반영 및 CI `everystate@0.4.6` 통과.
   - **머지 완료된 Split PR A(`ark-planning#20`, `image-lifecycle`) 통합 정합성**: 트레이스 파일 수(`7`개)와 스위트 엔트리(`storage-day2` `1`개)를 불변 유지하여 `specs/tla/manifest.json`과 `scripts/tla/test.mjs`의 `image-lifecycle`(`4` traces) + `storage-day2`(`7` traces) 합산(`16`개 스위트 / `88`개 트레이스) 구성을 수정 없이 그대로 통과한다.
2. **`ark-proto` (`v0.4.0` 동결 계약 — `main` 머지 완료 `713f48c`)**:
   - `common.proto`(`23..29`), `storage.proto`(`draining = 12`), `storage_admin.proto`(`force` 예약 제거, `WatchNodeDisks`, `NodeDiskProbeService`) 무수정 동결 스텁 사용.
3. **`ark-os-image` (Stage 1/3 Flux 소유권 분리 · CSI PSA · 정적 APF `ark-pvc-create` · 무권한 `ark-disk-probe` · 최소 권한 RBAC)**:
   - Stage 1: 4개 CSI `Namespace` `privileged` PSA 추가, 4개 대기 `HelmRelease` 제거(`state.git` 이관), `StorageClass/local-path` & `ConfigMap/local-path-config`에 `ssa: IfNotPresent` + `prune: disabled` 부여.
   - Talos 설정(`talos/controlplane.yaml` & `pkg/installer/talos.go`): `iscsi_tcp`/`configfs`, `/var/lib/longhorn`·`/var/mnt` `extraMounts`, `ark-control-plane` 전용 `kubernetesTalosAPIAccess` 반영.
   - Stage 3: `receiver.yaml`에 `ark-storage-infra`·`ark-storage-clusters` 추가, `ark-core.yaml` 및 `rbac.yaml`에 정적 `PriorityLevelConfiguration/ark-pvc-create` + `FlowSchema/ark-pvc-create`(`matchingPrecedence: 3`, `verbs: ["create", "patch"]`), RBAC `0`개인 `DaemonSet/ark-disk-probe`, `Role/default/ark-kubernetes-endpoint-reader`, `Role/kube-system/ark-apiserver-pod-reader`, `flowcontrol` 읽기 전용 및 `/metrics` `get`, `ValidatingAdmissionPolicy`(`ark-pvc-fence-*`) RBAC 반영 및 `pkg/dagverify` 정적 감사 규칙 동기화.
4. **`ark-control-plane` (`pkg/storageadmin` · 다중 APIServer 펜스/2단계 분리 `/metrics` 해소 실측 · 사전 펜스 풀 생성/드레인/툼스톤 · 하드웨어 고유 `stable_id` `NodeDiskProbeService`)**:
   - `ActivateAndVerifyPoolFenceQuiescence`: 검증 가능 클러스터 범위 게이트(`FlowSchema/ark-pvc-create` `verbs: ["create", "patch"]` + 전 엔드포인트 `/metrics` + 무재시작 및 `POST|PATCH|APPLY` 불확정 쓰기 `0`건 베이스라인; 미충족 시 `POOL_QUIESCENCE_VERIFICATION_UNSUPPORTED` Fail-Closed 거부), `default/kubernetes` `EndpointSlice` + `Ready` 컨트롤 플레인 `Node` 1:1 대조 및 모든 `kube-apiserver` 직접 다이얼 `DryRun: ["All"]` 거부 실측(`AllEnforced`), 그리고 `Gather()` 관측 찢김을 막는 **2단계 분리 `/metrics` 조회**(Pass 1: 전 서버 `ark-pvc-create`+`exempt` `executing==0` 선확정 `ObserveFenceInFlightZero` → Pass 2: 별도 후속 조회로 전 서버 `POST|PATCH|APPLY` 누적 오류·타임아웃 무증가 및 `process_start_time_seconds` 불변 재확인 `VerifyFenceQuiesced`; 미해소·불확정·불연속 시 즉시 `AbortCreatePool`/`AbortDrainPool`) 구현.
   - 신규 풀 사전 펜스 예약(`BeginCreatePool` → `ObserveFenceInFlightZero` → `VerifyFenceQuiesced` → `VerifyZeroOrphanPVCsForCreate` → Git 커밋 → 라이브 `StorageClass` 확인 후 `ReleaseCreateFenceAfterLiveSC` / `AbortCreatePool`), 2단계 실측 `Quiesced` 풀 드레인 및 영구 툼스톤(`POOL_NAME_TOMBSTONED`), `NodeDiskProbeService`(`TokenReview` + `pod.Spec.NodeName` 격리 + `ProbeNodeDisks` 라이브 재검증), 하드웨어 고유 WWN/시리얼 전용 `stable_id`(`bus_path`/`by-path` 전면 금지) 기반 Talos/Rook 렌더러 및 Go `conform` 테스트.
5. **`ark-web-console` (`StorageView` Stage 1 & Stage 2 HCI Zero-Green UI)**:
   - `+ Add Storage Backend / Pool` 드로어(NFS, iSCSI, `local-path` 노드 경로, CSI 원클릭 활성화), `Set Default` 버튼, 사전 펜스 생성·실측 `Quiesced` 드레인·영구 퇴역(`Tombstoned`) 상태 배지, `WatchNodeDisks` 실시간 HCI 빈 디스크 확장(`bus_path` 진단 전용 표기 및 `stable_id == ""` 디스크 선택 비활성화) 구현.
6. **Live E2E Verification Gate (`VM 2072 ark-lab-01`, `https://192.168.200.72:30443`)**:
   - VM `2072` 최신 빌드 배포 후 (1) `kubectl auth can-i`로 `default` `endpointslices`/`endpoints`, `kube-system` `pods`, `flowschemas` 읽기 및 `/metrics` `get` 최소 권한과 `SA/ark-disk-probe` 쓰기 권한 `0` 확인, (2) 신규 풀 생성 중 예약 펜스 동작·`/metrics` 인플라이트 해소 검증 및 라이브 `StorageClass` 준비 후 해제 확인, (3) 드레인 중 `ValidatingAdmissionPolicy` 외부 `Pending` PVC 차단·실측 `Quiesced` 통과·삭제 후 동일 풀 이름 영구 재사용 거부(`POOL_NAME_TOMBSTONED`) 확인, (4) 기본 풀 전환 과도기 명시적 클래스 바인딩 및 고유 하드웨어 `/dev/disk/by-id` 기반 빈 디스크 라이브 HCI 확장 검증.

# Ark Cloud OS Phase 6 (`v0.4.0`) 아키텍처 및 계약 명세서 (r2): 내부 이미지 저장소(Glance) & Day-2 스토리지 관리 (Stage 1 · Stage 2 HCI)

- **문서 경로**: `docs/phase6-glance-day2-storage.md`
- **계약 기준 커밋 (`ark-proto#2` r2)**: `d8da3ee` (`proto/ark/v1/{common,image,storage,storage_admin,workload}.proto`)
- **정형 검증 아티팩트**:
  - [ImageLifecycle.tla](../specs/tla/ImageLifecycle.tla) / [ImageLifecycle.cfg](../specs/tla/ImageLifecycle.cfg)
  - [StorageDay2.tla](../specs/tla/StorageDay2.tla) / [StorageDay2.cfg](../specs/tla/StorageDay2.cfg)
  - 샘플 `conform` 트레이스 6종: `../specs/tla/traces/{image_01..03,storage_01..03}.ndjson`
- **작성자**: Keel Architect (`ark` 구조·계약·경계 설계 & `everystate@0.4.6` TLA+ 모델 검증)
- **기준 베이스라인 (`v0.3.2` on `origin/main`)**:
  - `ark-os-image` (`Talos v1.9.5`, `Kubernetes v1.32.3`, `Flux v2.5.1`, `Kube-OVN v1.13.15`, `KubeVirt v1.4.0`, `CDI v1.61.0`)
  - `ark-control-plane` (`v0.3.2`, `GOMEMLIMIT=48MiB` / Pod limit `64Mi`, `ClusterSyncer`, `GitEngine` + `FluxNotifier`)
  - `ark-proto` (`v0.3.2` 호환 `v0.4.0` 가산 계약, `buf lint` & `buf breaking` `FILE` 호환 필수)
  - `ark-web-console` (`v0.3.2`, nginx `:8443` reverse proxy + Zero-Green React/TS UI)
- **실클러스터 E2E 검증 타겟**: 격리 랩 VM `2072` (`ark-lab-01`, `https://192.168.200.72:30443`, `admin`/`admin`)

---

## 1. 핵심 요약 및 구조 설계 후보 비교 (`poteto-mode`)

**전용 `ark-images` 네임스페이스의 계약 우선(Contract-First) 청크 업로드·고정 IP URL 인제스트 CDI 카탈로그와 `state.git` 내부 2계층 스토리지 GitOps(`ark-storage-infra` `./storage/infra` → `ark-storage-clusters` `./storage/clusters`), 그리고 K8s 쓰기 권한이 `0`개인 노드 격리형 디스크 프로브(`NodeDiskProbeService`) + 안정 식별자(`stable_id`) 기반 사전 재검증을 결합해 OS 재설치나 Flux 소유권 충돌 없이 Glance형 내부 이미지 저장소와 Day-2 외부·HCI 스토리지 확장을 완결한다.**

### 1.1 핵심 경계별 아키텍처 후보 대조 및 채택 근거

#### 경계 A — 내부 이미지 저장소(`ark-images`) 인제스트 및 상태 소유권 모델
- **후보 A1 (채택: `ark-images` K8s/CDI 런타임 실행 + 계약 우선 ConnectRPC 청크 스트리밍 + 컨트롤 플레인 고정 IP URL 인제스트)**:
  - 모든 골든 이미지(`Upload` 및 `URL` 공통)는 `ark-images` 네임스페이스에 **`source.upload` CDI `DataVolume`**(`cdi.kubevirt.io/storage.bind.immediate.requested: "true"` + 명시적 `storageClassName`)과 `DataSource`로만 생성하며, **CDI `source.http` 직접 다운로드는 전면 금지**한다.
  - 브라우저 파일 업로드는 별도 비규격 REST 경로 대신 `ark-proto`에 정의된 **`ImageService.{InitImageUpload, UploadImageChunk, CompleteImageUpload, AbortImageUpload}`** ConnectRPC 절차로만 전송한다. 컨트롤 플레인이 세션 토큰·연속 `sequence_number`·`byte_offset`·청크 크기 상한(`max_chunk_bytes = 4 MiB`)·`36 KiB` 매직 바이트를 검증한 뒤 `io.Pipe()`와 `64 KiB` 고정 버퍼로 `cdi-uploadproxy`(`/v1beta1/upload`)에 중계하며, 취소·타임아웃 시 미완성 `DataVolume`/`PVC`를 즉시 회수한다.
  - URL 임포트(`CreateImageFromUrl`) 역시 `ark-control-plane` 내부에서 커스텀 `DialContext`(DNS 해석 결과 전수 Tier 0/1 검증 후 **검증된 IP 리터럴로 직접 연결**)와 `CheckRedirect`(최대 5홉, 매 홉 스킴·호스트·포트·고정 IP 재검증)를 거쳐 `cdi-uploadproxy`로 스트리밍함으로써 DNS 리바인딩·리다이렉트 SSRF·CDI 직접 우회 경로를 원천 차단한다.
- **후보 A2 (기각: `state.git/images/`에 `DataVolume` YAML을 커밋하거나 CDI `source.http`에 URL 직접 위임)**:
  - Flux 비동기 적용 대기 때문에 `UploadReady` + `UploadTokenRequest` 동기 파이프라인이 성립하지 않으며, 업로드 중단 시 Flux가 삭제된 미완성 `DataVolume`을 되살리는 레이스가 발생한다. 또한 CDI `cdi-importer` 파드에 `source.http`를 위임하면 컨트롤 플레인 검증 직후 DNS 리바인딩이나 `302` 리다이렉트로 `169.254.169.254` 또는 클러스터 내부 대역이 뚫린다 (`ImageLifecycle.tla` 변이 검증 `IMUT-2`로 입증).

| 평가 항목 | 후보 A1 (계약 우선 청크 RPC + 고정 IP `cdi-uploadproxy` 인제스트) | 후보 A2 (`state.git` `DataVolume` / CDI `source.http` 위임) |
| :--- | :---: | :---: |
| `ark-proto` 단일 계약 기반 타입 안전 청크 전송·완료·취소 | ✓ | — |
| 다중 홉 리다이렉트 및 DNS 리바인딩 SSRF 원천 차단 | ✓ | — |
| 업로드 중단·타임아웃 시 고아 `DataVolume`/스크래치 PVC 즉시 제거 | ✓ | — |
| `ark-control-plane` 재시작 시 카탈로그 100% 무손실 복원 (`ark-images` Watch) | ✓ | ✓ |
| `GOMEMLIMIT=48MiB` 환경에서 수십 GiB 이미지 저메모리 스트리밍 | ✓ | — |

#### 경계 B — Stage 1 부트스트랩(`ark-stage-1-csi-git`) vs Day-2 스토리지 GitOps 소유권·비원자 적용·2단계 풀 드레인
- **후보 B1 (채택: Stage 1 `IfNotPresent` 시드 + 2계층 `./storage/{infra,clusters}` + 명시적 `storageClassName` 고정 + 2단계 풀 드레인/라이브 펜스)**:
  - `ark-stage-1-csi-git`(`ark-bootstrap`, `prune: true`, `24h`)에는 부트스트랩 필수 배관(5개 CSI `Namespace` `privileged` PSA, 4개 `HelmRepository`, `local-path-provisioner` Deployment/RBAC, `PVC/ark-state-git`)만 남기고, `StorageClass/local-path`와 `ConfigMap/local-path-config` 두 리소스에만 **`kustomize.toolkit.fluxcd.io/ssa: IfNotPresent`** + **`kustomize.toolkit.fluxcd.io/prune: disabled`**를 부여한다. 4개 대기 `HelmRelease`는 전량 `state.git`으로 이관한다.
  - `state.git` 스토리지를 `ark-storage-infra`(`./storage/infra`: 내장 K8s/Flux 리소스)와 `ark-storage-clusters`(`./storage/clusters`, `dependsOn: [ark-storage-infra]`: `CephCluster`·`CephBlockPool`·Longhorn 노드 디스크 CR)로 2계층 분리한다.
  - 기본 풀 전환(`SetDefaultStoragePool`) 시 `state.git`에서는 항상 단일 기본 풀(`GitExactlyOneDefaultPool`)을 유지하되, Flux `kustomize-controller`가 `StorageClass`를 객체별로 순차 적용하는 동안 일시적으로 라이브 기본 클래스가 `0`개 또는 `2`개일 수 있으므로 **모든 Ark 생성 PVC/DataVolume에 빈 `""` 대신 명시적 `spec.storageClassName`을 고정**(`NewArkPVCsAlwaysExplicitClass`)한다.
  - 풀 삭제(`DeleteStoragePool`)는 **`force` 옵션을 전면 제거**하고, 활성/대기/종료 중 PVC가 `1`개라도 있으면 예외 없이 거부하며, `Active -> Draining -> 라이브 StorageClass 선제 펜스 삭제 -> PVC 0개 재검증 -> Git 커밋 제거(외부 바인딩 경합 발견 시 Active 복귀)`의 2단계 드레인 프로토콜로 삭제 경합을 차단한다.
- **후보 B2 (기각: 단일 `./storage` Kustomization 배치 및 Git 즉시 삭제)**:
  - 미설치 Rook/Longhorn CRD 때문에 `HelmRelease` 활성화 자체가 Dry-Run 데드락에 빠지며(`SMUT-6`), Git에서 풀을 바로 지우면 Flux 적용 전 라이브 `StorageClass`에 막판 바인딩된 PVC의 풀이 유실된다(`SMUT-1`).
- **후보 B3 (기각: Stage 1에 `HelmRelease` 유지 + K8s 직접 패치)**:
  - 24시간 주기 Stage 1 재조정이 Day-2 설정을 덮어쓰고 이중 기본 풀 장애를 유발한다(`SMUT-5`).

| 평가 항목 | 후보 B1 (`IfNotPresent` + 2계층 GitOps + 명시적 클래스 고정 + 2단계 드레인) | 후보 B2 (단일 `./storage` + 즉시 삭제) | 후보 B3 (K8s 직접 패치) |
| :--- | :---: | :---: | :---: |
| 신규 클러스터 Stage 1 콜드 부트 및 24시간 재조정 무간섭 | ✓ | ✓ | — |
| Rook-Ceph / Longhorn 최초 활성화 시 미설치 CRD 데드락 차단 | ✓ | — | ✓ |
| Flux 객체별 비원자 기본 풀 전환 중 신규 볼륨/VM 오배치 방지 | ✓ | — | — |
| 삭제 직전 외부(Out-of-band) PVC 바인딩 경합 무손실 방어 | ✓ | — | — |

#### 경계 C — Talos `v1.9.5` 노드 물리 디스크 탐색, 노드별 보고 격리, 안정 식별자(`stable_id`) 및 사전 재검증
- **후보 C1 (채택: K8s 쓰기 권한 `0`개 `ark-disk-probe` + `TokenReview` 노드 귀속 검증 + `stable_id` 클레임/CEL + 적용 직전 라이브 재검증)**:
  - 비특권 읽기 전용 `ark-disk-probe` DaemonSet(`UID 65532`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]`, 원시 `/dev/sdX` 미마운트)은 **어떤 Kubernetes 쓰기 RBAC(`ConfigMap` 패치 권한 포함)도 보유하지 않는다**. 대신 투영된 ServiceAccount 토큰(`audience: ark-disk-probe`)으로 `ark-control-plane`의 `NodeDiskProbeService.ReportNodeDisks`를 호출하고, 컨트롤 플레인이 `TokenReview` + 실제 `Pod.spec.nodeName == req.node_name` 귀속을 검증해 타 노드 보고서 위변조를 원천 차단한다(`PerNodeProbeIsolation`).
  - 물리 디스크 선택·예약·Talos `UserVolumeConfig` CEL·Rook-Ceph `CephCluster` 디바이스 지정은 가변 슬롯명(`/dev/sdb`)이 아니라 **불변 하드웨어 안정 식별자(`stable_id`: WWN/`by-id`/직렬번호/`bus_path` + `expected_size_bytes`)**로만 수행하며, 안정 ID가 없는 디스크는 거부(`DISK_STABLE_ID_UNAVAILABLE`)한다.
  - 15초 캐시와 실제 적용 사이의 디스크 핫스왑/교체 레이스를 막기 위해, 자동·가이드 프로비저닝 직전과 가이드 마운트 후 Longhorn 등록 직전에 **`NodeDiskProbeService.ProbeNodeDisks` 동기 라이브 재검증**(및 Talos API 활성 시 라이브 디스크 대조)을 강제하고 프로브 응답 불가 또는 신원 변경 시 즉시 실패(`DISK_VERIFICATION_UNAVAILABLE` / `DISK_IDENTITY_CHANGED`)시킨다.
- **후보 C2 (기각: 공용 `ConfigMap` 쓰기 Role + `/dev/sdb` 장치명 선택 + 15초 캐시 단독 신뢰)**:
  - 침해된 단일 노드 프로브가 다른 노드의 디스크 인벤토리 `ConfigMap`을 덮어쓸 수 있고(`SMUT-3`), 15초 캐시 조회 후 `/dev/sdb`가 다른 데이터 디스크로 교체되면 엉뚱한 디스크가 포맷·파괴된다(`SMUT-2`).

| 평가 항목 | 후보 C1 (`NodeDiskProbeService` 노드 격리 + `stable_id` + 라이브 재검증) | 후보 C2 (공용 `ConfigMap` 쓰기 + `/dev/sdb` 캐시 신뢰) |
| :--- | :---: | :---: |
| 수동 `talosconfig` 시크릿 없이 기존 `v0.3.2` 클러스터 즉시 탐색 | ✓ | ✓ |
| 노드 A 프로브 침해 시 노드 B 디스크 보고서 위변조 차단 | ✓ | — |
| 15초 캐시 이후 디스크 핫스왑/교체 시 오포맷 원천 차단 | ✓ | — |
| 프로브 통신 단절 시 Fail-Closed 거부 보장 | ✓ | — |

---

## 2. 라이브 VM `Provisioning` 고착 근본 원인 및 즉시 수정 계약

### 2.1 `ark-lab-01` 라이브 버그 연쇄 메커니즘 (코드 실측 확인)

`v0.3.2` 코드베이스와 `ark-lab-01` 실측 진단 대조 결과, `prod-core` 테넌트에서 만든 서브넷과 VM이 `RECONCILING` / `Provisioning`에 멈춘 원인은 아래 3단계 검증 누락의 결합이다:

1. **프런트엔드 하드코딩 폴백 (`ark-web-console/src/views/NetworksView.tsx:102`)**:
   - `informer.go`는 Kube-OVN 기본 내장 `Vpc/ovn-cluster`를 `"system"` 테넌트로 분류한다.
   - 신규 테넌트(`prod-core`)에 커스텀 VPC가 아직 `0`개일 때 `vpcs` 배열이 비어 있어 `vpc_id: selectedVpcId || vpcs[0]?.id || "vpc-prod"`가 클러스터에 존재하지 않는 **`"vpc-prod"`**를 주입했다.
2. **백엔드 Preflight 미존재 VPC·서브넷 통과 버그 (`ark-control-plane/pkg/validator/validator.go:527,765,368-376`)**:
   - `preflightSubnet`이 호출한 `validateNetworkRefOwner`는 `v.store.GetVpc("", trimmed)`가 `ok == false`(미존재 VPC)일 때 충돌 없음(`"", false`)을 반환해 타 테넌트 VPC만 막고 아예 없는 `"vpc-prod"`는 통과시켰다.
   - `preflightWorkload`에서도 `Static IP`를 비워 두면(`ipStr == ""`, 자동 IPAM) 서브넷 존재 검증이 건너뛰어졌다.
3. **순정 Kube-OVN `v1.13.15` 웹훅 부재로 DryRun 통과 후 컨트롤러 고착**:
   - `spec.vpc: "vpc-prod"`가 SSA `DryRunAll`과 Flux 적용을 통과한 뒤 `kube-ovn-controller`가 미존재 VPC 때문에 논리 스위치를 만들지 못해 `virt-launcher` CNI 샌드박스가 무한 대기했다.

### 2.2 정확한 수정 규격 (`ark-web-console` + `ark-control-plane`)

1. **`ark-web-console/src/views/NetworksView.tsx`**:
   - `"vpc-prod"` 문자열을 제거하고 기본 폴백을 **`"ovn-cluster"`**(`selectedVpcId || vpcs[0]?.id || "ovn-cluster"`)로 교체한다.
   - `New Subnet` 드로어에 명시적 **Target VPC `<select>` 드롭다운**을 추가하여 테넌트 전용 VPC 목록과 함께 항상 `"ovn-cluster (Shared Default Cluster VPC)"`를 선택할 수 있게 노출한다.
2. **`ark-control-plane/pkg/validator/validator.go` & `pkg/server/handlers.go`**:
   - 존재성 검증 헬퍼 2종(`vpcExistsForTenant`, `subnetExistsForTenant`)을 추가한다:
     - `adapters.IsSharedVpcName(vpcID)`(`"ovn-cluster"`)이면 `(true, "")`.
     - 스테이징 오버레이(`ov`) 및 `v.store.GetVpc("", vpcID)`에서 테넌트 소유 여부를 확인하고, 미존재 시 **`VPC_NOT_FOUND`**, 타 테넌트 소유 시 **`OWNER_CONFLICT`**로 즉시 거부한다.
     - `preflightWorkload` 및 `preflightFloatingIP`에서 자동 IPAM(`ip_address == ""`)을 포함한 모든 NIC의 `subnet_id`에 대해 `subnetExistsForTenant`를 강제해 미존재 서브넷(`SUBNET_NOT_FOUND`)을 차단하고, `CreateSubnet` 직접 RPC 핸들러도 동일 `Validator` 경로를 거치도록 통일한다.

---

## 3. `ark-proto` `v0.4.0` 확정 가산 계약 (`ark-proto#2` r2 `d8da3ee` 원문 100% 일치)

> [!IMPORTANT]
> 아래 계약은 `buf lint`(`STANDARD`), `buf breaking --against '.git#branch=origin/main'`(`FILE`), Go 계약 테스트, TypeScript `tsc --noEmit`을 모두 통과한 `ark-proto#2` r2(`d8da3ee`) 확정본 원문이다. 모든 구현(`ark-control-plane`, `ark-web-console`)은 별도 비규격 REST 엔드포인트 없이 이 Protobuf/ConnectRPC 계약만 사용한다.

### 3.1 `proto/ark/v1/common.proto` — `ActionType` 감사 이벤트 enum 가산 항목

```protobuf
  ACTION_TYPE_CREATE_IMAGE = 21;
  ACTION_TYPE_DELETE_IMAGE = 22;
  ACTION_TYPE_ENABLE_STORAGE_BACKEND = 23;
  ACTION_TYPE_DISABLE_STORAGE_BACKEND = 24;
  ACTION_TYPE_CREATE_STORAGE_POOL = 25;
  ACTION_TYPE_UPDATE_STORAGE_POOL = 26;
  ACTION_TYPE_DELETE_STORAGE_POOL = 27;
  ACTION_TYPE_SET_DEFAULT_STORAGE_POOL = 28;
  ACTION_TYPE_PROVISION_NODE_DISK = 29;
```

### 3.2 `proto/ark/v1/workload.proto` (확정 원문 — 쓰기 전용 `CloudInitInput` & 읽기 전용 `CloudInitReference` 분리)

```protobuf
syntax = "proto3";

package ark.v1;

import "ark/v1/common.proto";
import "google/protobuf/timestamp.proto";

enum WorkloadKind {
  WORKLOAD_KIND_UNSPECIFIED = 0;
  WORKLOAD_KIND_VM = 1;
  WORKLOAD_KIND_POD = 2;
}

enum PowerAction {
  POWER_ACTION_UNSPECIFIED = 0;
  POWER_ACTION_START = 1;
  POWER_ACTION_STOP = 2;
  POWER_ACTION_FORCE_STOP = 3;
  POWER_ACTION_RESTART = 4;
  POWER_ACTION_PAUSE = 5;
  POWER_ACTION_RESUME = 6;
}

enum ConsoleKind {
  CONSOLE_KIND_UNSPECIFIED = 0;
  CONSOLE_KIND_VNC = 1;
  CONSOLE_KIND_SERIAL = 2;
  CONSOLE_KIND_POD_EXEC = 3;
}

message NetworkAttachment {
  string nic_name = 1;
  string subnet_id = 2;
  string ip_address = 3;
  string mac_address = 4;
  string floating_ip = 5;
  uint32 vlan_id = 6;
}

message VolumeAttachment {
  string volume_id = 1;
  string storage_pool = 2;
  uint64 size_gib = 3;
  string mount_path = 4;
  bool bootable = 5;
}

message CloudInitReference {
  string username = 1;
  repeated string ssh_authorized_keys = 2;
  string secret_name = 3;
  bool password_configured = 4;
}

message CloudInitInput {
  string username = 1;
  string password = 2;
  repeated string ssh_authorized_keys = 3;
}

message WorkloadSpec {
  uint32 vcpu = 1;
  uint64 memory_mib = 2;
  string image_ref = 3;
  string gpu_profile = 4;
  repeated NetworkAttachment nics = 5;
  repeated VolumeAttachment volumes = 6;
  map<string, string> labels = 7;
  string image_id = 8;
  uint64 boot_disk_gib = 9;
  string boot_storage_pool = 10;
  CloudInitReference cloud_init = 11;
}

message WorkloadTelemetry {
  double cpu_percent = 1;
  uint64 memory_used_mib = 2;
  uint64 disk_iops = 3;
  uint64 net_rx_bps = 4;
  uint64 net_tx_bps = 5;
}

message Workload {
  string id = 1;
  string tenant_id = 2;
  string name = 3;
  WorkloadKind kind = 4;
  WorkloadStatus status = 5;
  string status_detail = 6;
  string node_name = 7;
  WorkloadSpec spec = 8;
  WorkloadTelemetry telemetry = 9;
  RevisionRef revision = 10;
  google.protobuf.Timestamp created_at = 11;
  ResourceRelations relations = 12;
}

message ListWorkloadsRequest {
  string tenant_id = 1;
  WorkloadKind kind_filter = 2;
  string query = 3;
}

message ListWorkloadsResponse {
  repeated Workload workloads = 1;
}

message GetWorkloadRequest {
  string tenant_id = 1;
  string id = 2;
}

message GetWorkloadResponse {
  Workload workload = 1;
}

message CreateWorkloadRequest {
  string tenant_id = 1;
  string name = 2;
  WorkloadKind kind = 3;
  WorkloadSpec spec = 4;
  string target_node = 5;
  CloudInitInput cloud_init_input = 6;
}

message CreateWorkloadResponse {
  Workload workload = 1;
  MutationReceipt receipt = 2;
}

message UpdateWorkloadRequest {
  string tenant_id = 1;
  string id = 2;
  WorkloadSpec spec = 3;
  CloudInitInput cloud_init_input = 4;
}

message UpdateWorkloadResponse {
  Workload workload = 1;
  MutationReceipt receipt = 2;
}

message DeleteWorkloadRequest {
  string tenant_id = 1;
  string id = 2;
  bool delete_volumes = 3;
}

message DeleteWorkloadResponse {
  MutationReceipt receipt = 1;
}

message PowerActionWorkloadRequest {
  string tenant_id = 1;
  string id = 2;
  PowerAction action = 3;
}

message PowerActionWorkloadResponse {
  Workload workload = 1;
  MutationReceipt receipt = 2;
}

message LiveMigrateWorkloadRequest {
  string tenant_id = 1;
  string id = 2;
  string target_node = 3;
}

message LiveMigrateWorkloadResponse {
  Workload workload = 1;
  MutationReceipt receipt = 2;
}

message OpenConsoleTicketRequest {
  string tenant_id = 1;
  string workload_id = 2;
  ConsoleKind kind = 3;
  string container_name = 4;
}

message OpenConsoleTicketResponse {
  string ticket = 1;
  string ws_path = 2;
  google.protobuf.Timestamp expires_at = 3;
}

message WatchWorkloadsRequest {
  string tenant_id = 1;
}

message WatchWorkloadsResponse {
  WatchEventType event_type = 1;
  Workload workload = 2;
  string deleted_id = 3;
}

service WorkloadService {
  rpc ListWorkloads(ListWorkloadsRequest) returns (ListWorkloadsResponse);
  rpc GetWorkload(GetWorkloadRequest) returns (GetWorkloadResponse);
  rpc CreateWorkload(CreateWorkloadRequest) returns (CreateWorkloadResponse);
  rpc UpdateWorkload(UpdateWorkloadRequest) returns (UpdateWorkloadResponse);
  rpc DeleteWorkload(DeleteWorkloadRequest) returns (DeleteWorkloadResponse);
  rpc PowerActionWorkload(PowerActionWorkloadRequest) returns (PowerActionWorkloadResponse);
  rpc LiveMigrateWorkload(LiveMigrateWorkloadRequest) returns (LiveMigrateWorkloadResponse);
  rpc OpenConsoleTicket(OpenConsoleTicketRequest) returns (OpenConsoleTicketResponse);
  rpc WatchWorkloads(WatchWorkloadsRequest) returns (stream WatchWorkloadsResponse);
}
```

### 3.3 `proto/ark/v1/storage.proto` (확정 원문 — `StoragePool.draining = 12` 포함)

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

### 3.4 `proto/ark/v1/image.proto` (확정 원문 — 계약 우선 청크 전송 · 완료 · 취소 RPC)

```protobuf
syntax = "proto3";

package ark.v1;

import "ark/v1/common.proto";
import "google/protobuf/timestamp.proto";

enum ImageFormat {
  IMAGE_FORMAT_UNSPECIFIED = 0;
  IMAGE_FORMAT_QCOW2 = 1;
  IMAGE_FORMAT_RAW = 2;
  IMAGE_FORMAT_IMG = 3;
  IMAGE_FORMAT_ISO = 4;
  IMAGE_FORMAT_OCI = 5;
}

enum ImageSourceType {
  IMAGE_SOURCE_TYPE_UNSPECIFIED = 0;
  IMAGE_SOURCE_TYPE_UPLOAD = 1;
  IMAGE_SOURCE_TYPE_URL = 2;
  IMAGE_SOURCE_TYPE_OCI = 3;
}

enum ImageStatus {
  IMAGE_STATUS_UNSPECIFIED = 0;
  IMAGE_STATUS_PENDING_UPLOAD = 1;
  IMAGE_STATUS_UPLOADING = 2;
  IMAGE_STATUS_IMPORTING = 3;
  IMAGE_STATUS_READY = 4;
  IMAGE_STATUS_FAILED = 5;
  IMAGE_STATUS_DELETING = 6;
}

message CatalogImage {
  string id = 1;
  string name = 2;
  string os_family = 3;
  string arch = 4;
  ImageFormat format = 5;
  ImageSourceType source_type = 6;
  string source_ref = 7;
  string storage_pool = 8;
  uint64 size_bytes = 9;
  uint64 virtual_disk_gib = 10;
  uint64 min_disk_gib = 11;
  ImageStatus status = 12;
  uint32 progress_pct = 13;
  string status_message = 14;
  string sha256_checksum = 15;
  uint32 active_clones = 16;
  google.protobuf.Timestamp created_at = 17;
}

message ListImagesRequest {
  ImageStatus status_filter = 1;
  ImageFormat format_filter = 2;
  string query = 3;
}

message ListImagesResponse {
  repeated CatalogImage images = 1;
}

message CreateImageFromUrlRequest {
  string name = 1;
  string os_family = 2;
  string arch = 3;
  ImageFormat format = 4;
  string source_url = 5;
  string storage_pool = 6;
  uint64 virtual_disk_gib = 7;
  string sha256_checksum = 8;
}

message CreateImageFromUrlResponse {
  CatalogImage image = 1;
  MutationReceipt receipt = 2;
}

message InitImageUploadRequest {
  string name = 1;
  string os_family = 2;
  string arch = 3;
  ImageFormat format = 4;
  string storage_pool = 5;
  uint64 expected_size_bytes = 6;
  uint64 virtual_disk_gib = 7;
  string sha256_checksum = 8;
}

message InitImageUploadResponse {
  CatalogImage image = 1;
  reserved 2;
  reserved "upload_path";
  string upload_session_token = 3;
  uint64 max_upload_bytes = 4;
  google.protobuf.Timestamp expires_at = 5;
  uint32 max_chunk_bytes = 6;
}

message UploadImageChunkRequest {
  string image_id = 1;
  string upload_session_token = 2;
  uint64 sequence_number = 3;
  uint64 byte_offset = 4;
  bytes data = 5;
}

message UploadImageChunkResponse {
  uint64 bytes_received = 1;
  uint64 next_sequence_number = 2;
  uint32 progress_pct = 3;
}

message CompleteImageUploadRequest {
  string image_id = 1;
  string upload_session_token = 2;
  uint64 total_chunks = 3;
  uint64 total_bytes = 4;
  string sha256_checksum = 5;
}

message CompleteImageUploadResponse {
  CatalogImage image = 1;
  MutationReceipt receipt = 2;
}

message AbortImageUploadRequest {
  string image_id = 1;
  string upload_session_token = 2;
  string reason = 3;
}

message AbortImageUploadResponse {
  CatalogImage image = 1;
  MutationReceipt receipt = 2;
}

message RegisterOciImageRequest {
  string name = 1;
  string os_family = 2;
  string arch = 3;
  string oci_ref = 4;
  uint64 min_disk_gib = 5;
}

message RegisterOciImageResponse {
  CatalogImage image = 1;
  MutationReceipt receipt = 2;
}

message DeleteImageRequest {
  string id = 1;
}

message DeleteImageResponse {
  MutationReceipt receipt = 1;
}

message WatchImagesRequest {}

message WatchImagesResponse {
  WatchEventType event_type = 1;
  CatalogImage image = 2;
  string deleted_id = 3;
}

service ImageService {
  rpc ListImages(ListImagesRequest) returns (ListImagesResponse);
  rpc CreateImageFromUrl(CreateImageFromUrlRequest) returns (CreateImageFromUrlResponse);
  rpc InitImageUpload(InitImageUploadRequest) returns (InitImageUploadResponse);
  rpc UploadImageChunk(UploadImageChunkRequest) returns (UploadImageChunkResponse);
  rpc CompleteImageUpload(CompleteImageUploadRequest) returns (CompleteImageUploadResponse);
  rpc AbortImageUpload(AbortImageUploadRequest) returns (AbortImageUploadResponse);
  rpc RegisterOciImage(RegisterOciImageRequest) returns (RegisterOciImageResponse);
  rpc DeleteImage(DeleteImageRequest) returns (DeleteImageResponse);
  rpc WatchImages(WatchImagesRequest) returns (stream WatchImagesResponse);
}
```

### 3.5 `proto/ark/v1/storage_admin.proto` (확정 원문 — `force` 제거 · `WatchNodeDisks` · `NodeDiskProbeService`)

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

## 4. Pillar 1 상세 설계 — 내부 이미지 저장소 (OpenStack Glance 스타일) & 불변 버전 `cloud-init`

```mermaid
sequenceDiagram
    participant UI as ark-web-console
    participant NGX as nginx (:30443/:8443)<br/>/ark.v1.ImageService/UploadImageChunk<br/>(client_max_body_size 5m, unbuffered)
    participant CP as ark-control-plane<br/>(io.Pipe + 64 KiB Streaming)
    participant K8S as K8s API (ark-images)
    participant UP as cdi-uploadproxy (:443)
    participant CDI as cdi-uploadserver

    UI->>CP: 1. ImageService.InitImageUpload(name, format, expected_size_bytes, pool)
    CP->>K8S: Create DataVolume (source.upload, bind.immediate=true, explicit storageClassName) + DataSource
    CP-->>UI: upload_session_token + max_chunk_bytes (4 MiB) + expires_at
    loop seq = 0 .. N-1 (ordered bounded chunks <= 4 MiB)
        UI->>NGX: 2. ImageService.UploadImageChunk(image_id, token, seq, byte_offset, data)
        NGX->>CP: ConnectRPC binary POST (unbuffered)
        CP->>CP: Verify token, seq==next_seq, offset==bytes_received, len<=4MiB<br/>On seq=0: acquire uploadSem, check 36 KiB magic & QCOW2 virtual_size,<br/>Request UploadTokenRequest -> open io.Pipe() to cdi-uploadproxy
        CP->>UP: Stream 64 KiB io.CopyBuffer over TLS /v1beta1/upload
        UP->>CDI: Convert/write to Golden PVC
        CP-->>UI: UploadImageChunkResponse(bytes_received, next_seq, progress_pct)
    end
    UI->>CP: 3. ImageService.CompleteImageUpload(image_id, token, total_chunks, total_bytes, sha256)
    CP->>CP: Verify counts & SHA-256 -> close PipeWriter -> await DataSource Ready -> invalidate token
    CP-->>UI: WatchImages stream (IMAGE_STATUS_READY)
```

### 4.1 `ark-images` 전용 네임스페이스, 즉시 바인딩, 최소 권한 CDI 클론 RBAC

1. **`WaitForFirstConsumer` 데드락 방지 및 명시적 `storageClassName` 고정**:
   - `CDI`는 `HonorWaitForFirstConsumer`를 활성화하고 있으며 기본 `local-path`는 `WaitForFirstConsumer`다. 소비자 파드가 없는 골든 이미지가 `PendingFirstConsumer`에 멈추지 않도록 `ark-images`에 생성하는 **모든 골든 `DataVolume`에 `metadata.annotations["cdi.kubevirt.io/storage.bind.immediate.requested"] = "true"`와 비어 있지 않은 명시적 `spec.storage.storageClassName`을 강제**한다.
2. **최소 권한 교차 네임스페이스 CDI 클론 RBAC (`LeastPrivilegeCloneRBAC`)**:
   - `system:authenticated`나 `system:serviceaccounts` 같은 와일드카드 그룹은 절대 바인딩하지 않는다. 임의의 테넌트 주체나 서비스 계정이 `ark-images`의 `datavolumes/source`를 직접 복제할 수 있으면 `ark-control-plane`의 `IMAGE_STATUS_READY` 사전 검사와 `active_clones` 참조 카운팅을 우회할 수 있기 때문이다.
   - `ark-os-image/bootstrap/stage-2-kubevirt/ark-images.yaml`은 **오직 승인된 3개 컨트롤러 `ServiceAccount`만** `RoleBinding/ark-images/allow-tenant-clones`에 바인딩한다:
     ```yaml
     apiVersion: v1
     kind: Namespace
     metadata:
       name: ark-images
       labels:
         ark.cloudos.io/managed: "true"
         pod-security.kubernetes.io/enforce: baseline
       annotations:
         kustomize.toolkit.fluxcd.io/prune: disabled
     ---
     apiVersion: rbac.authorization.k8s.io/v1
     kind: ClusterRole
     metadata:
       name: ark-cdi-image-cloner
     rules:
       - apiGroups: ["cdi.kubevirt.io"]
         resources: ["datavolumes/source"]
         verbs: ["create"]
     ---
     apiVersion: rbac.authorization.k8s.io/v1
     kind: RoleBinding
     metadata:
       name: allow-tenant-clones
       namespace: ark-images
     roleRef:
       apiGroup: rbac.authorization.k8s.io
       kind: ClusterRole
       name: ark-cdi-image-cloner
     subjects:
       - kind: ServiceAccount
         name: virt-controller
         namespace: kubevirt
       - kind: ServiceAccount
         name: kustomize-controller
         namespace: flux-system
       - kind: ServiceAccount
         name: ark-control-plane
         namespace: ark-system
     ```
   - `ServerSideDryRunner` 검증 시 테넌트 네임스페이스의 `VirtualMachine` 생성 권한은 기존처럼 요청자 Impersonation으로 검증하되, 교차 네임스페이스 `DataSource` 참조 가능 여부는 `ark-control-plane` 카탈로그 상태(`IMAGE_STATUS_READY`)와 자체 SA 권한으로 검증한다.
   - **필수 RBAC 단위 테스트 및 라이브 클러스터 검증 게이트**:
     - 매니페스트 정적 단위 테스트(`pkg/dagverify`): `allow-tenant-clones`의 `subjects`가 정확히 위 3개 `ServiceAccount`와 일치하고 `Group`(`system:authenticated`, `system:serviceaccounts`)이 `0`개인지 검증한다.
     - 라이브 클러스터 `kubectl auth can-i` 검증 매트릭스:
       - `kubectl auth can-i create datavolumes/source -n ark-images --as=system:serviceaccount:kubevirt:virt-controller` → **`yes`**
       - `kubectl auth can-i create datavolumes/source -n ark-images --as=system:serviceaccount:flux-system:kustomize-controller` → **`yes`**
       - `kubectl auth can-i create datavolumes/source -n ark-images --as=system:serviceaccount:ark-system:ark-control-plane` → **`yes`**
       - `kubectl auth can-i create datavolumes/source -n ark-images --as=system:serviceaccount:prod-core:default` → **`no`**

### 4.2 3대 이미지 인제스트 경로 상세 계약

#### 경로 (a) 계약 우선 청크 스트리밍 업로드 (`InitImageUpload` → `UploadImageChunk` → `CompleteImageUpload` / `AbortImageUpload`)
- **Nginx ConnectRPC 바이너리 청크 라우트 (`ark-web-console/nginx/default.conf.template`)**:
  - 비규격 REST `/api/v1/images/.../upload` 경로는 사용하지 않는다. ConnectRPC 표준 바이너리 절차 경로에 `5m` 본문 상한(`max_chunk_bytes = 4 MiB` + Protobuf 프레이밍 여유분)과 무버퍼 프록시를 적용한다:
    ```nginx
    location = /ark.v1.ImageService/UploadImageChunk {
        client_max_body_size 5m;
        proxy_request_buffering off;
        proxy_buffering off;
        proxy_http_version 1.1;
        proxy_ssl_verify off;
        proxy_read_timeout 120s;
        proxy_send_timeout 120s;
        proxy_pass ${ARK_CONTROL_PLANE_UPSTREAM};
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Connection "";
    }
    ```
- **컨트롤 플레인 청크 세션 및 `io.Pipe()` 중계 (`pkg/images/upload.go`, `GOMEMLIMIT=48MiB` 보호)**:
  1. **`InitImageUpload`**:
     - `max_upload_bytes` (기본 `32 GiB`), `max_chunk_bytes = 4,194,304` (`4 MiB`), 세션 유휴 만료 `expires_at = now + 15m`(청크 수신 시 슬라이딩 갱신), 암호학적 랜덤 `upload_session_token`을 발급한다.
     - 할당 PVC 크기: `pvcGiB = max(req.VirtualDiskGib, ceil(float64(req.ExpectedSizeBytes)*1.15 / GiB), 1)`.
  2. **`UploadImageChunk` (`OrderedBoundedChunkUpload`)**:
     - 세션별 배타적 뮤텍스 아래에서 (a) 토큰 유효성·만료·요청자 바인딩, (b) **`req.SequenceNumber == session.nextSeq`** (순서 역전·누락·재전송 청크 즉시 `INVALID_ARGUMENT: CHUNK_SEQUENCE_MISMATCH` 거부), (c) **`req.ByteOffset == session.bytesReceived`** (`CHUNK_OFFSET_MISMATCH` 거부), (d) `0 < len(req.Data) <= max_chunk_bytes` 및 누적 바이트 상한을 검증한다.
     - 최초 청크(`sequence_number == 0`, 또는 초기 `36 KiB` 헤더 누적 시점)에서 동시 업로드 세마포어(`maxUploadSlots = 2`)를 획득하고 포맷 매직 바이트 및 `QCOW2` 헤더 가상 디스크 크기(`offset 24..31` Big-Endian `uint64 <= pvcGiB`)를 선검증한다(초과 시 `VIRTUAL_SIZE_EXCEEDS_DISK`로 즉시 중단 및 정리).
     - `DataVolume/<id>`의 `UploadReady` 확인 후 `UploadTokenRequest`를 발급받고, 백그라운드 고루틴이 `io.Pipe()`의 `PipeReader`를 고정 `64 KiB` `io.CopyBuffer`로 `https://cdi-uploadproxy.cdi.svc.cluster.local:443/v1beta1/upload`에 스트리밍한다. 각 `UploadImageChunk` 호출은 증분 `sha256.Hash`를 갱신하며 `PipeWriter`에 기록한다.
  3. **`CompleteImageUpload`**:
     - `total_chunks == session.nextSeq`, `total_bytes == session.bytesReceived`(`expected_size_bytes > 0`이면 정확히 일치), 선택적 `sha256_checksum` 해시 일치를 확인한 뒤 `PipeWriter.Close()`로 업스트림 전송을 마감하고, `cdi-uploadproxy` `200 OK` 및 `DataSource` `Ready=True` 도달 후 세션 토큰을 폐기·세마포어를 반납하며 `IMAGE_STATUS_READY`로 전환한다.
  4. **`AbortImageUpload` 및 유휴 타임아웃 스위퍼 (`NoOrphanUploadOrFailedVolumes`)**:
     - 명시적 `AbortImageUpload` 호출, 매직 바이트·체크섬 불일치, `cdi-uploadproxy` 실패, 또는 `15m` 유휴 만료 시 `PipeWriter.CloseWithError`로 스트림을 즉시 끊고 토큰 폐기·세마포어 해제와 함께 미완성 `DataVolume/<id>` 및 `PVC/<id>`를 삭제한다.

#### 경로 (b) 컨트롤 플레인 고정 IP URL 임포트 (`CreateImageFromUrl`) — 리다이렉트·DNS 리바인딩·CDI 우회 원천 차단
- **CDI `source.http` 전면 제거**:
  - CDI `cdi-importer` 파드가 외부 URL을 직접 다운로드하는 `source.http` `DataVolume`은 **어떤 경로에서도 생성하지 않는다** (`dvSourceKind != "DirectHTTP"`).
  - 대신 `CreateImageFromUrl`은 `ark-images`에 **`source.upload` `DataVolume`**을 생성하고, `ark-control-plane` 내부 보안 다운로더(`pkg/images/url_import.go`)가 직접 바이트를 받아 `64 KiB` 버퍼로 `cdi-uploadproxy`에 스트리밍한다.
- **연결 시점 고정 IP `DialContext` + 홉별 `CheckRedirect` (`NoBlockedTargetEverDialed`)**:
  1. **커스텀 `DialContext` (DNS 리바인딩 차단)**:
     - 연결 시마다 `LookupIPAddr`로 얻은 **모든 IPv4/IPv6 주소**를 아래 3계층 SSRF 정책으로 검사하고, 통과한 **검증된 IP 리터럴(`net.JoinHostPort(verifiedIP.String(), port)`)로 TCP 소켓을 직접 연결**한다(TLS SNI `ServerName`은 검증된 원본 호스트명으로 고정). 사전 검증과 실제 소켓 연결 사이에 두 번째 DNS 조회가 존재하지 않으므로 DNS 리바인딩 공격이 원천 차단된다.
  2. **커스텀 `CheckRedirect` (리다이렉트 SSRF 차단)**:
     - 최대 **5홉**까지만 허용하며(`> 5`홉 시 `SSRF_TOO_MANY_REDIRECTS`), **매 리다이렉트 홉마다** 스킴(`https://` 기본, `http://`는 `--image-import-allow-http=true`일 때만 허용하며 비허용 `https -> http` 다운그레이드 차단), 금지 호스트 접미사(`*.cluster.local`, `*.svc`, `localhost`), 허용 포트을 재검증하고 교차 오리진 민감 헤더를 제거한 뒤 다시 고정 IP `DialContext`를 통과시킨다. 차단 대상이 한 홉이라도 감지되면 소켓 연결 전에 즉시 중단하고 부분 `DataVolume`/`PVC`를 회수한다.
  3. **심층 방어 `NetworkPolicy` (`cdi` 네임스페이스)**:
     - `ark-os-image/bootstrap/stage-2-kubevirt/ark-images.yaml`에 `cdi` 네임스페이스 `cdi-importer` 파드의 메타데이터(`169.254.0.0/16`) 및 임의 외부 이그레스를 차단하는 `NetworkPolicy`를 함께 배포해 CDI 직접 우회 경로를 네트워크 계층에서도 봉쇄한다.

| 등급 | 대상 IP / 도메인 / 포트 범위 | 정책 (`v0.4.0` 모든 홉·모든 해석 IP 공통 적용) |
| :--- | :--- | :--- |
| **Tier 0 — 무조건 영구 차단** | • 클라우드 메타데이터·링크로컬: `169.254.0.0/16` (`169.254.169.254` 포함), `fe80::/10`<br>• 루프백·미지정·멀티캐스트: `127.0.0.0/8`, `::1/128`, `0.0.0.0/8`, `224.0.0.0/4`, `ff00::/8`<br>• K8s 내부 대역: Pod `10.244.0.0/16`, Service `10.96.0.0/12`, Kube-OVN Join `100.64.0.0/16`<br>• 클러스터 내부 도메인: `*.cluster.local`, `*.svc`, `localhost`<br>• 클러스터 소속 모든 `Node.InternalIP` (`:6443`, `:50000`, `:10250`, `:30443` 등 전 포트) | **어떤 플래그·리다이렉트로도 연결 불가 (`SSRF_BLOCKED_TARGET`)** (`NoBlockedTargetEverDialed`) |
| **Tier 1 — 홈랩 사설 LAN (RFC1918 / ULA)** | `192.168.0.0/16`, `172.16.0.0/12`, `10.0.0.0/8`, `fc00::/7` (단 Tier 0 대역과 모든 클러스터 `Node.InternalIP` 제외), 포트 `80/443/8000/8080/8443` | `--image-import-allow-private-lan=true`(홈랩 프로필) 또는 `--image-import-allowed-cidrs` 일치 시에만 허용 |
| **Tier 2 — 공인 글로벌 유니캐스트** | 공식 클라우드 이미지 미러 (`cloud-images.ubuntu.com`, `cloud.debian.org`, `download.fedoraproject.org` 등) | `https://` 기본 허용 (`http://`는 `--image-import-allow-http=true`일 때만 허용) |

#### 경로 (c) OCI `containerDisk` 카탈로그 등록 (`RegisterOciImage`)
- `ark-images` 네임스페이스에 `ConfigMap/img-oci-<id>`(`labels: {"ark.cloud/catalog-image": "true"}`)를 생성하며 생성 즉시 `IMAGE_STATUS_READY`(`progress_pct = 100`)가 된다.
- UI 드로어 1클릭 공식 프리셋 4종:
  - `quay.io/kubevirt/cirros-container-disk-demo:latest` (`CirrOS 0.6`, `min_disk_gib: 1`)
  - `quay.io/containerdisks/ubuntu:24.04` (`Ubuntu 24.04 LTS`, `min_disk_gib: 10`)
  - `quay.io/containerdisks/debian:12` (`Debian 12 Bookworm`, `min_disk_gib: 10`)
  - `quay.io/containerdisks/fedora:44` (`Fedora Cloud`, `min_disk_gib: 10`)

### 4.3 VM 부팅 통합 (`dataVolumeTemplates`) 및 불변 버전 `cloudInitNoCloud` Secret · 안전 GC 계약

1. **`BuildVirtualMachineYAML`(`pkg/adapters/manifests.go`) 이미지 부팅 분기 (직접 `source.http` 무방출)**:
   - **분기 1 (`spec.image_id` -> `Upload`/`URL` 골든 이미지)**:
     - `Validator.preflightWorkload`가 `image.Status == IMAGE_STATUS_READY`임을 강제하며(`IMAGE_NOT_READY` 거부), `bootDiskGiB = max(spec.boot_disk_gib, image.MinDiskGib, image.VirtualDiskGib, 10)` 및 **명시적 비공백 `bootPool = nonEmpty(spec.boot_storage_pool, gitDefaultPool)`**을 확정한다.
     - 디스크 이미지(`QCOW2`/`RAW`/`IMG`)는 `VirtualMachine.spec.dataVolumeTemplates`에 `sourceRef: {kind: "DataSource", name: image.Id, namespace: "ark-images"}`와 명시적 `storage.storageClassName: bootPool`을 방출한다.
     - 설치용 `ISO` 이미지는 클론된 ISO를 `cdrom`(`bootOrder: 1`, `bus: sata`)으로 마운트하고 빈 루트 `DataVolume`(`source.blank: {}`, `<vm>-root`, 명시적 `storageClassName: bootPool`, `bootOrder: 2`, `bus: virtio`)을 함께 생성한다.
   - **분기 2 (`spec.image_id` -> `OCI` 카탈로그 또는 OCI 레지스트리 `spec.image_ref`)**:
     - 기존과 100% 호환되는 `containerDisk: {image: resolvedOciRef}`를 방출한다.
   - **분기 3 (UI `From URL` 원스텝 워크플로 — 카탈로그 경유 강제)**:
     - `VirtualMachine.spec.dataVolumeTemplates`에는 **절대 `source.http`를 방출하지 않는다**(백엔드 `Validator`는 `spec.image_ref`에 원시 `http://`·`https://` URL이 직접 들어오면 `URL_IMAGE_MUST_IMPORT_FIRST`로 거부). UI에서 URL 부팅을 선택하면 `ImageService.CreateImageFromUrl`로 카탈로그에 먼저 안전 인제스트(`NoBlockedTargetEverDialed`)하고 `IMAGE_STATUS_READY` 도달 즉시 해당 `image_id` `DataSource`를 클론해 VM을 생성한다.
2. **쓰기 전용 `CloudInitInput` 및 불변 버전 `Secret/<tenant>/<vm>-cloudinit-<ver>` + 안전 GC (`NoUnapprovedCloudInitExposed`, `NoReferencedSecretDeleted`, `NoPlaintextCloudInitInGit`)**:
   - **타입 수준 비밀번호 유출 차단**:
     - 비밀번호는 쓰기 요청 전용 메시지 `CreateWorkloadRequest.cloud_init_input` / `UpdateWorkloadRequest.cloud_init_input`(`CloudInitInput`)에만 존재한다.
     - 조회·목록·스트림 메시지(`WorkloadSpec.cloud_init` `CloudInitReference`)에는 `username`, `ssh_authorized_keys`, `secret_name`, `password_configured`만 존재하고 `password` 필드 자체가 없으므로 직렬화 유출이 구조적으로 불가능하다.
   - **불변 버전 Secret 선행 생성 → Git 커밋 → 무참조 버전 전용 GC 프로토콜**:
     1. **`PrepareCloudInitSecret` (불변 버전 생성)**:
        - 고정 이름 `<vm>-cloudinit`을 덮어쓰지 않는다! 입력된 비밀번호를 서버 메모리에서 랜덤 16바이트 솔트 기반 **SHA-512 crypt(`$6$rounds=656000$<salt>$<hash>`)**로 단방향 해시하여 `#cloud-config`를 조합하고, 콘텐츠 해시 접미사가 붙은 새 버전 이름 **`Secret/<tenant>/<vm>-cloudinit-<ver>`**(예: `web-vm-01-cloudinit-v1-9f82c1a4`)를 **`immutable: true`**, `data.userdata` 소문자 키, `labels: {"ark.cloud/workload": "<vm>", "ark.cloud/cloudinit-secret": "true"}`, `annotations: {"kustomize.toolkit.fluxcd.io/prune": "disabled"}`로 먼저 생성한다(`ValidateTransaction` 시에는 `DryRunAll`만 수행).
     2. **`CommitVmCloudInit` (Git 참조 전환)**:
        - `gitengine.Lease` 아래에서 `state.git`의 `VirtualMachine` 매니페스트 `cloudInitNoCloud.secretRef.name`이 새 불변 버전 `<vm>-cloudinit-<ver>`를 가리키도록 커밋한다(평문·해시 Git 기록 `0`바이트).
     3. **`FailVmCloudInitCommit` (커밋 실패 시 기존 VM 100% 무오염 보존)**:
        - 만약 `PrepareCloudInitSecret` 이후 Git Lease 충돌이나 I/O 오류로 Git 커밋이 실패하더라도, 기존 버전 `<vm>-cloudinit-<ver_old>`는 `immutable: true`로 전혀 수정되지 않았고 `state.git` 및 라이브 `VirtualMachine`/`VMI`도 여전히 `<ver_old>`를 가리키므로 기존 VM이 재부팅되어도 미승인 `cloud-init` 설정이 절대 노출되지 않는다(`NoUnapprovedCloudInitExposed`).
     4. **`GcUnreferencedCloudInitSecret` (이중 참조 확인 기반 안전 회수)**:
        - 컨트롤 플레인 GC는 `ark.cloud/cloudinit-secret=true` Secret 중 아래 **세 조건을 모두 만족하는 무참조 버전만** 삭제한다(`NoReferencedSecretDeleted`):
          - `secret.Name != vmGitSecretRef` (`state.git` `HEAD` 매니페스트가 참조하지 않음),
          - `secret.Name != vmLiveSecretRef` (라이브 K8s `VirtualMachine` 및 실행/종료 중인 `VirtualMachineInstance`가 참조하지 않음),
          - 현재 진행 중인 `Prepare -> Commit` 트랜잭션 슬롯에 속하지 않음(커밋 실패 시 즉시 슬롯 해제되어 회수 가능, VM 완전 삭제 및 라이브 VMI 소멸 시 모든 버전 회수).

---

## 5. Pillar 2 상세 설계 — Day-2 스토리지 백엔드, 비원자 기본 풀 전환 & 2단계 풀 드레인 (Stage 1)

### 5.1 Flux 소유권 아키텍처 및 Talos `v1.9.5` CSI PSA 보강

```mermaid
flowchart TD
    subgraph BOOT["GitHub: ark-bootstrap (ark-stage-1-csi-git, 24h, prune: true)"]
        NS["5 CSI Namespaces<br/>(enforce: privileged + prune: disabled)"]
        HR_REPO["4 Flux HelmRepositories<br/>(csi-driver-nfs, democratic-csi, longhorn, rook-release)"]
        LP_DEP["local-path-provisioner Deployment + RBAC<br/>+ PVC/ark-state-git (storageClassName: local-path)"]
        LP_SEED["Bootstrap Seeds ONLY (ssa: IfNotPresent + prune: disabled)<br/>StorageClass/local-path + ConfigMap/local-path-config"]
    end

    subgraph STATE["Internal Bare Repo: state.git (ark-control-plane)"]
        INFRA["Kustomization/ark-storage-infra<br/>(path: ./storage/infra, prune: true, wait: false)<br/>- 4 CSI HelmReleases (suspend true/false)<br/>- ConfigMap/local-path-config (Override)<br/>- All StorageClasses (draining / default annotations)<br/>- Stable-ID Disk Claim ConfigMaps"]
        CLUSTERS["Kustomization/ark-storage-clusters<br/>(path: ./storage/clusters, dependsOn: ark-storage-infra,<br/>prune: true, wait: false, retryInterval: 15s)<br/>- CephCluster (by-id fullpath) + CephBlockPool<br/>- Longhorn Node Disk Specs"]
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
         <pool-name>.yaml                     # Day-2 StorageClass (2단계 드레인 검증 후 제거 시 자동 prune)
       claims/
         <node>--<stable-id-sha256-12>.yaml   # 안정 식별자 기반 HCI 물리 디스크 상호배제 클레임
     clusters/
       .gitkeep
       rook-ceph-cluster.yaml                 # CephCluster/rook-ceph/rook-ceph (by-id/by-path fullpath 전용)
       rook-ceph-pool-<name>.yaml             # CephBlockPool / CephFilesystem
   ```
3. **`EnsureStorageInfraSeed` 무중단 마이그레이션 & `FluxNotifier` 확장**:
   - `ark-control-plane` 기동 시 `storage/infra/pools/local-path.yaml`이 아직 없으면 라이브 `StorageClass/local-path`, `ConfigMap/local-path-config`, 4개 `HelmRelease`에 `kustomize.toolkit.fluxcd.io/prune: disabled`를 먼저 스탬핑한 뒤 `./storage/infra/**` 초기 시드 커밋을 기록한다.
   - `Receiver/ark-tenant-webhook` 및 `Role/ark-flux-kustomization-reader`는 `[ark-tenants, ark-storage-infra, ark-storage-clusters]`만 대상으로 확장한다(`ark-static-infra` 제외 유지).

### 5.2 백엔드·외부 풀·비원자 기본 풀 전환 대응 및 2단계 무강제(`No-Force`) 풀 드레인 삭제

1. **대기 CSI 원클릭 활성화/일시중지 (`SetStorageBackendEnabled`)**:
   - `storage/infra/backends/<id>.yaml`의 `spec.suspend`를 전환 커밋하고 `WatchStorageBackends`로 `STANDBY -> ACTIVATING -> READY / DEGRADED`를 실시간 스트리밍한다. 소속 풀(`Active`/`Draining`), 바인딩/대기 PVC, 또는 클레임된 HCI 디스크가 하나라도 있으면 일시중지를 거부한다.
2. **외부 스토리지 풀 (NFS & iSCSI) 및 `local-path` 경로 편집**:
   - **NFS (`csi-driver-nfs`)**: Tier 0 SSRF/루프백/클러스터 노드 차단, 정규화된 `/...` `share`, 화이트리스트 `mount_options` 검증 후 `StorageClass`(`provisioner: nfs.csi.k8s.io`) 및 `csi-driver-nfs` 활성화를 단일 커밋으로 기록한다.
   - **iSCSI / SAN (`democratic-csi`)**: CHAP 비밀번호·드라이버 YAML은 `Secret/democratic-csi/<pool>-driver-config`(`prune: disabled`)에만 저장하고 Git에는 `existingConfigSecret` 참조와 `StorageClass`만 커밋한다.
   - **`local-path` 경로 편집**: `/var/lib/...` 또는 `/var/mnt/...` 하위의 정규화 경로만 허용하며 `/var/lib/{etcd,kubelet,containerd,cni,openvswitch,ovs-config,rook}` 중첩을 차단한다.
3. **객체별 비원자 Flux 기본 풀 전환과 명시적 `storageClassName` 고정 (`GitExactlyOneDefaultPool`, `LiveDefaultConvergedWhenSynced`, `NewArkPVCsAlwaysExplicitClass`)**:
   - `SetDefaultStoragePool`은 대상 풀 백엔드가 `READY`(HCI 풀은 준비된 디스크/클러스터 보유)이고 풀이 `draining == false`일 때, **`gitengine.Lease` 단일 Git 커밋**에서 대상 풀에만 `storageclass.kubernetes.io/is-default-class: "true"`, 나머지 모든 풀에 `"false"`를 기록한다(`GitExactlyOneDefaultPool`).
   - 그러나 Flux `kustomize-controller`는 라이브 K8s API에 `StorageClass` 오브젝트를 **하나씩 순차 SSA 적용**하므로, 첫 객체만 반영되고 중단·재시도되는 과도기(`infraSynced == false`)에는 라이브 클러스터의 기본 `StorageClass`가 일시적으로 **`0`개(기존 기본 해제 먼저 적용) 또는 `2`개(신규 기본 설정 먼저 적용)**일 수 있다.
   - 이 과도기에도 볼륨·이미지·VM 부트 디스크가 미바인딩되거나 엉뚱한 풀에 배치되지 않도록, **`ark-control-plane`이 생성하는 모든 `PersistentVolumeClaim` 및 CDI `DataVolume`은 빈 `""` 대신 `resolvedPool := nonEmpty(reqPool, gitDefaultPool)`을 계산해 명시적 `spec.storageClassName: <resolvedPool>`을 항상 박아 넣는다**(`NewArkPVCsAlwaysExplicitClass`). Flux 재시도가 완료되면(`infraSynced == true`) 라이브 기본 풀은 정확히 `{gitDefaultPool}`로 수렴한다(`LiveDefaultConvergedWhenSynced`).
4. **무강제(`No-Force`) 2단계 풀 드레인 + 라이브 펜스 + 재검증 삭제 (`ActivePVCsBlockDeleteAndSuspend`)**:
   - `DeleteStoragePoolRequest`에서 `force` 필드는 영구 삭제·예약(`reserved 2; reserved "force";`)되었다.
   - **즉시 거부 조건**: (1) `local-path` 풀(`PROTECTED_SYSTEM_POOL`), (2) 현재 `default_pool == true` 또는 라이브 기본 어노테이션이 남아 있는 풀(`CANNOT_DELETE_DEFAULT_POOL`), (3) 전체 네임스페이스(`ark-system`, `ark-images`, 모든 테넌트·CSI 네임스페이스)에 `spec.storageClassName == poolName`인 `Bound`·`Pending`·`Terminating` PVC 또는 진행 중인 Ark 할당이 `1`개라도 존재하는 경우(`POOL_HAS_ACTIVE_PVCS`), (4) 소속 HCI 디스크 클레임이 남아 있는 경우.
   - **2단계 드레인 실행 순서 (`Active -> Draining -> Absent`)**:
     ```text
     [Active] --(a) BeginDrainPool (draining=true, ssa:Ignore, 신규 Ark 할당 즉시 차단)--> [Draining (live SC 존재)]
        |                                                                                      |
        |                       (b) 진행 중 Ark 할당 0건 확인 & (c) 라이브 StorageClass 선제 삭제(Fence)
        |                                                                                      v
        +<--(d2) 외부 PVC 경합 감지 시 AbortDrainPool (Active 복귀 + Flux SC 복원)-- [Draining (live SC 펜스됨)]
                                                                                               |
                                           (d1) 비캐시 K8s API 재조회: PVC 0건 & 대기 할당 0건 재확정
                                                                                               v
                                                                      [Absent (state.git 풀 파일 삭제 커밋)]
     ```
     - **(a) `BeginDrainPool`**: `gitengine.Lease` 아래에서 PVC `0`건·진행 중 할당 `0`건을 확인하고 인메모리 할당 게이트 및 `storage/infra/pools/<pool>.yaml`에 `ark.cloud/draining: "true"` + `kustomize.toolkit.fluxcd.io/ssa: Ignore`를 커밋한다(`StoragePool.draining = true`). 이 시점부터 모든 신규 Ark 볼륨·이미지·VM 할당은 해당 풀에 진입할 수 없다.
     - **(b) 진행 중 할당 소진 대기**: 드레인 전환 직전에 진입했던 동시 요청 카운터(`inFlightAlloc`)가 `0`이 될 때까지 대기하고 PVC `0`건을 확인한다.
     - **(c) 라이브 `StorageClass` 펜스 삭제**: `state.git`에는 풀 매니페스트를 유지한 채 K8s API에서 라이브 `StorageClass/<pool>`을 먼저 삭제(`livePoolExists = false`)하여 `kubectl` 등 외부(Out-of-band) 요청이 더 이상 이 클래스로 바인딩할 수 없게 물리적으로 펜싱한다(`ssa: Ignore` 덕분에 Flux가 펜싱 중 클래스를 되살리지 않음).
     - **(d) 펜스 후 비캐시 재검증 및 최종 커밋 / 안전 복귀**: kube-apiserver 비캐시 목록 조회로 전체 네임스페이스 PVC가 여전히 `0`건이고 라이브 `StorageClass`가 부재함을 재확인한다. `0`건이면 `storage/infra/pools/<pool>.yaml` 삭제를 `state.git`에 최종 커밋(`Absent`)한다. 만약 (a)~(c) 사이의 짧은 창에 외부 PVC가 라이브 `StorageClass`를 보고 바인딩되었다면 드레인을 즉시 중단(`AbortDrainPool`)해 `Active`(`ssa: Override`)로 되돌리고 Flux가 라이브 `StorageClass`를 복원하게 한 뒤 `POOL_HAS_ACTIVE_PVCS` 오류를 반환한다.

---

## 6. Pillar 3 상세 설계 — 노드 격리형 디스크 탐색, `stable_id` 클레임 & 라이브 재검증 HCI 확장 (Stage 2)

### 6.1 K8s 쓰기 권한 `0`개 디스크 프로브 (`ark-disk-probe` & `NodeDiskProbeService`)

`ark-os-image/bootstrap/stage-3-ark-core/ark-core.yaml`에 배포하는 `DaemonSet/ark-disk-probe`는 기존 공용 `ConfigMap` 쓰기 방식을 완전히 폐기하고 **노드별 암호학적 신원이 검증된 RPC 푸시 + 동기 라이브 질의** 구조로 동작한다:

1. **최소 권한 컨테이너 & RBAC `0`개 (`PerNodeProbeIsolation`)**:
   - `ServiceAccount/ark-system/ark-disk-probe`에는 **어떤 Kubernetes `Role`이나 `ClusterRole`도 바인딩하지 않는다**(클러스터 API 쓰기 권한 `0`).
   - `automountServiceAccountToken: false`로 기본 토큰을 끄고, `audience: "ark-disk-probe"`(`expirationSeconds: 3600`)가 지정된 투영(Projected) ServiceAccount 토큰 볼륨과 클러스터 내부 CA 번들만 읽기 전용으로 마운트한다.
   - 컨테이너 보안 컨텍스트: `runAsNonRoot: true`, `runAsUser: 65532`, `runAsGroup: 65532`, `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`, `capabilities: {drop: ["ALL"]}`, `hostPID: false`, `hostNetwork: false`.
   - 호스트 읽기 전용 마운트(원시 `/dev/sdX` 블록 디바이스 노드는 절대 마운트하지 않음): `/sys` → `/host/sys:ro`, `/run/udev/data` → `/host/udev:ro`, `/dev/disk` → `/host/dev-disk:ro`, `/var` → `/host/var:ro` (`HostToContainer` `mountinfo` 파싱 전용).
2. **`NodeDiskProbeService.ReportNodeDisks` 노드 귀속 검증**:
   - 프로브 파드는 `15s` 주기 및 마운트/디바이스 변화 감지 시 `ark-control-plane`의 `NodeDiskProbeService.ReportNodeDisks`를 호출한다.
   - `ark-control-plane`은 Bearer 토큰에 대해 `authentication.k8s.io/v1` **`TokenReview`(`audiences: ["ark-disk-probe"]`)**를 수행한 뒤:
     1. `status.user.username == "system:serviceaccount:ark-system:ark-disk-probe"`,
     2. 토큰 클레임 `extra["authentication.kubernetes.io/pod-name"]` 및 `extra["authentication.kubernetes.io/pod-uid"]` 추출,
     3. `ark-system` 파드 인포머(미스 시 직접 `GET`)에서 해당 `Pod`를 조회해 **`pod.UID == tokenPodUID`**, `pod.Spec.ServiceAccountName == "ark-disk-probe"`, `pod.DeletionTimestamp == nil`, 그리고 **`pod.Spec.NodeName == req.NodeName`**임을 검증한다.
   - 따라서 `node-b`에서 실행 중인 프로브 파드가 `node-a`의 `node_name`으로 보고서를 보내면 즉시 `PERMISSION_DENIED`로 차단된다(`PerNodeProbeIsolation`). 수락된 보고서는 인메모리 노드 캐시(`(podUID, report_generation)` 단조 증가)를 갱신하고 `StorageAdminService.WatchNodeDisks` 스트림으로 변경 이벤트를 브로드캐스트한다.
3. **`NodeDiskProbeService.ProbeNodeDisks` 동기 라이브 재검증 엔드포인트**:
   - 각 `ark-disk-probe` 파드는 내부 TLS 리스너에서 `NodeDiskProbeService.ProbeNodeDisks`만 노출하며, `ark-control-plane`의 투영 토큰(`audience: "ark-disk-probe-query"`, `system:serviceaccount:ark-system:ark-control-plane`)만 허용한다. 호출 즉시 `/host/sys`, `/host/udev`, `/host/dev-disk`, `/proc/self/mountinfo`를 **캐시 없이 실시간 재스캔**해 최신 `NodeDisk` 목록을 반환한다.

### 6.2 안정 식별자(`stable_id`) 강제, 4중 `OS_PROTECTED` 잠금 & 적용 직전 라이브 재검증

1. **`DISK_CLASSIFICATION_OS_PROTECTED` 4중 잠금 (`OSDiskNeverClaimedOrMutated`)**:
   - (a) `/proc/self/mountinfo`에서 `/host/var`(`EPHEMERAL`) 또는 `/system/state`를 뒷받침하는 `major:minor`의 부모 디스크,
   - (b) `/host/dev-disk/by-partlabel/{EFI,BIOS,BOOT,META,STATE,EPHEMERAL,CIDATA}` 또는 `by-label/{EFI,BOOT,STATE,EPHEMERAL,CIDATA}`의 부모 디스크,
   - (c) `/sys/block/<dev>/ro == "1"` 또는 `size_bytes < 1 GiB`,
   - (d) 노드의 유일한 물리 디스크(`len(nodePhysicalDisks) <= 1`).
2. **안정 식별자(`stable_id` + `expected_size_bytes`) 필수화 (`ForeignOrSwappedDiskNeverWiped`)**:
   - `/dev/sdb` 같은 커널 장치명은 부팅 순서나 핫스왑에 따라 언제든 다른 물리 디스크로 바뀔 수 있다.
   - `ark-disk-probe`는 각 물리 디스크에 대해 우선순위 `(1) WWN/NVMe EUI/NGUID (/dev/disk/by-id/wwn-* 또는 nvme-eui.*) -> (2) 벤더+시리얼 (/dev/disk/by-id/<bus>-<model>_<serial>) -> (3) PCI/SCSI 물리 버스 경로 (/dev/disk/by-path/<bus_path>)`로 정규화된 `stable_id`를 산출한다(파티션 접미사 `-partN` 제외).
   - 위 세 식별자가 모두 없는 가상/미식별 블록 디바이스는 `stable_id = ""`로 보고되며, `ProvisionNodeDisk` 호출 시 **`FAILED_PRECONDITION: DISK_STABLE_ID_UNAVAILABLE`로 프로비저닝을 거부**한다.
   - `ProvisionNodeDiskRequest`는 반드시 비어 있지 않은 `stable_id`와 `expected_size_bytes > 0`을 함께 전달해야 하며, `state.git` 디스크 클레임 역시 **`storage/infra/claims/<node>--<sha256-12(stable_id)>.yaml`**로 키잉한다(`DiskMutualExclusion`).
3. **적용 직전 동기 라이브 재검증 (`ProbeNodeDisks` + Talos API Fail-Closed)**:
   - `gitengine.Lease`를 잡은 직후, **아래 모든 시점에** 대상 노드의 `ark-disk-probe` 파드로 `ProbeNodeDisks`(타임아웃 `3s`)를 동기 호출하고 클러스터 내 Talos API가 활성화된 경우 Talos `Disks`/`DiscoveredVolumes` 라이브 상태까지 교차 대조한다:
     1. 자동 Talos 라이브 마운트(`ApplyConfiguration(NO_REBOOT)`) 및 Longhorn/Local 클레임 커밋 직전,
     2. 가이드 Talos 패치 발급(`AWAITING_TALOS_MOUNT`) 클레임 커밋 직전,
     3. 운영자가 가이드 Talos 패치를 실행한 뒤 마운트를 감지해 Longhorn 노드 디스크로 등록(`CompleteGuidedTalosMount`)하기 직전,
     4. Rook-Ceph Raw OSD 클레임 및 `CephCluster` 커밋 직전.
   - 프로브 파드가 응답하지 않거나 타임아웃되면 15초 캐시로 폴백하지 않고 **즉시 `UNAVAILABLE: DISK_VERIFICATION_UNAVAILABLE`로 거부**한다.
   - 실시간 스캔 결과 해당 `stable_id` 디스크가 사라졌거나, `size_bytes != req.expected_size_bytes`이거나, `OS_PROTECTED`이거나, 예상 상태(클레임 전 `FREE_RAW`; 가이드 마운트 완료 시 정확히 해당 `stable_id` 블록 디바이스가 `/var/mnt/ark-<hash>`에 XFS 마운트된 `MOUNTED_ARK`)와 다르면 **즉시 `ABORTED: DISK_IDENTITY_CHANGED`로 거부**하여 교체된 타 디스크 파괴를 원천 방지한다.

### 6.3 OS 재설치 없는 라이브 프로비저닝 실행 규격 (Longhorn vs Rook-Ceph)

```mermaid
flowchart LR
    REQ["ProvisionNodeDisk<br/>(node, stable_id, expected_size_bytes)"] --> VERIFY["동기 라이브 재검증<br/>NodeDiskProbeService.ProbeNodeDisks<br/>(+ Talos Disks API)"]
    VERIFY -->|"미응답 / 신원·크기 불일치"| REJ["Fail-Closed 거부<br/>DISK_VERIFICATION_UNAVAILABLE /<br/>DISK_IDENTITY_CHANGED"]
    VERIFY -->|"일치 & FREE_RAW 확정"| CHOICE{"HCI 타겟"}
    CHOICE -->|"Local-Path / Longhorn"| TALOS{"클러스터 내<br/>Talos API 설정?"}
    TALOS -->|"예 (v0.4.0 기본)"| AUTO["Talos ApplyConfiguration(NO_REBOOT)<br/>UserVolumeConfig(!system_disk + stable_id + size)<br/>-> /var/mnt/ark-<id8> XFS 마운트"]
    TALOS -->|"아니오 (기존 v0.3.2)"| GUIDE["안정 ID CEL 패치 YAML 반환<br/>(AWAITING_TALOS_MOUNT)<br/>마운트 감지 후 재검증 통과 시 등록"]
    AUTO --> LH["state.git 커밋 + WatchNodeDisks READY"]
    GUIDE --> LH
    CHOICE -->|"Rook-Ceph OSD"| CEPH["Talos 패치 불필요 (Raw 유지)<br/>CephCluster devices[].name: /dev/disk/by-id/<stable><br/>단일노드 size=1 / 3+노드 HA size=3"]
```

#### (1) Local-Path / Longhorn 안정 ID CEL 라이브 포맷·마운트 (`HCI_PROVISION_TARGET_LOCAL_PATH | LONGHORN`)
- 마운트 경로와 볼륨명은 슬롯명(`ark-sdb`) 대신 안정 ID 해시 접미사 **`/var/mnt/ark-<id8>`**(`id8 = sha256(stable_id)[:8]`)을 사용하며, Talos `v1.9.5` `UserVolumeConfig` `diskSelector.match`에는 **절대 `disk.dev_path == "/dev/sdb"`를 쓰지 않고 하드웨어 안정 식별자와 정확한 바이트 크기를 결합**한다:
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
  *(WWN이 없는 VirtIO/NVMe 디스크는 `disk.serial == "<serial>"` 또는 `disk.bus_path == "<bus_path>"`를 사용하며 항상 `!system_disk && !disk.readonly && disk.size == <expected_size_bytes>u`를 함께 강제한다.)*
- 신규 `v0.4.0` 설치 이미지(`ark-os-image/talos/*.yaml` & `pkg/installer/talos.go`)는 `iscsi_tcp`, `configfs`, `/var/lib/longhorn` 및 `/var/mnt`(`bind, rshared, rw`) `extraMounts`, 그리고 `ark-system/ark-control-plane` 전용 `kubernetesTalosAPIAccess`를 기본 탑재한다.

#### (2) Rook-Ceph 안정 경로(`by-id`/`by-path`) Raw OSD 확장 (`HCI_PROVISION_TARGET_ROOK_CEPH`)
- 단일 `CommitWithLeaseCheck`에서 방출하는 `storage/clusters/rook-ceph-cluster.yaml`(`CephCluster/rook-ceph/rook-ceph`)은 `useAllNodes: false`, `useAllDevices: false`를 고정하고, **디바이스 지정에 절대 짧은 커널 이름(`name: "sdb"`)을 쓰지 않으며 검증된 안정 심볼릭 링크 전체 경로(`/dev/disk/by-id/...`, 부재 시 `/dev/disk/by-path/...`)만 기록**한다:
  ```yaml
  storage:
    useAllNodes: false
    useAllDevices: false
    nodes:
      - name: ark-lab-01
        devices:
          - name: /dev/disk/by-id/wwn-0x5000c500a1b2c3d4
  ```
- 따라서 클레임 커밋과 Flux `ark-storage-clusters` OSD Prepare 실행 사이에 `/dev/sdb` 슬롯의 디스크가 교체되더라도, 해당 `stable_id` 링크가 존재하지 않으면 OSD Prepare는 교체된 외부 디스크를 절대 건드리지 않는다(`ForeignOrSwappedDiskNeverWiped`).
- 단일 노드 랩(`storageNodes < 3`: `mon=1, mgr=1, failureDomain=osd, size=1`)과 3+ 노드 HA(`storageNodes >= 3`: `mon=3, mgr=2, failureDomain=host, size=3`) 프로필을 자동 적용한다(`CephTopologyProfileSafety`).

---

## 7. 최소 권한 RBAC 명세 (`deploy/k8s/rbac.yaml`, `ark-images.yaml`, `ark-core.yaml`)

> [!WARNING]
> 클러스터 전역 와일드카드(`*`), 전체 네임스페이스 임의 `secrets` 열람, `system:authenticated`/`system:serviceaccounts` 클론 바인딩, 그리고 `SA/ark-disk-probe`의 어떠한 Kubernetes 쓰기 RBAC도 부여하지 않는다.

| 주체 (`ServiceAccount`) | 스코프 / 바인딩 | API Group & Resources | Verbs (`resourceNames` / 조건 제한) | 용도 |
| :--- | :--- | :--- | :--- | :--- |
| `SA/ark-system/ark-disk-probe` | **RBAC 바인딩 없음 (`0`개)** | 없음 *(투영 토큰 `aud: ark-disk-probe`만 마운트)* | 없음 *(K8s API 쓰기 권한 `0`)* | 호스트 읽기 전용 스캔 후 `NodeDiskProbeService.ReportNodeDisks` 호출 |
| `SA/kubevirt/virt-controller`<br>`SA/flux-system/kustomize-controller`<br>`SA/ark-system/ark-control-plane` | `RoleBinding/ark-images/allow-tenant-clones` | `cdi.kubevirt.io`: `datavolumes/source` | `create` *(오직 위 3개 SA만 허용; 테넌트 SA 전면 차단)* | 승인된 카탈로그 이미지 교차 네임스페이스 클론 |
| `SA/ark-system/ark-control-plane` | `ClusterRole/ark-control-plane` | `authentication.k8s.io`: `tokenreviews` | `create` | `ark-disk-probe` 투영 토큰 검증 |
| `SA/ark-system/ark-control-plane` | `Role/ark-system/ark-probe-pod-verifier` | `""`: `pods` | `get, list, watch` | `pod.UID` 및 `pod.Spec.NodeName == req.NodeName` 귀속 검증 |
| `SA/ark-system/ark-control-plane` | `ClusterRole/ark-control-plane` | `storage.k8s.io`: `storageclasses`<br>`storage.k8s.io`: `csidrivers`, `volumeattachments`<br>`""`: `persistentvolumeclaims` | `storageclasses`: `get, list, watch, create, update, patch, delete` *(드레인 라이브 펜스 삭제 포함)*<br>나머지: `get, list, watch` | Day-2 풀 관리, 2단계 드레인 라이브 펜스 및 전 네임스페이스 PVC `0`건 재검증 |
| `SA/ark-system/ark-control-plane` | `ClusterRole/ark-control-plane` | `helm.toolkit.fluxcd.io`: `helmreleases`<br>`ceph.rook.io`: `cephclusters`, `cephblockpools`<br>`longhorn.io`: `nodes` | `get, list, watch` *(+ 마이그레이션용 각 CSI NS `Role` `patch`)* | CSI 어댑터 및 HCI 클러스터 상태 실시간 감시 |
| `SA/ark-system/ark-control-plane` | Tenant NS `Role` (테넌트 생성 시 프로비저닝) | `""`: `secrets` | `create, delete, get, list` *(불변 `immutable: true` `<vm>-cloudinit-<ver>` 생성 및 무참조 버전 GC 전용; `update`/`patch` 불필요)* | 버전별 불변 `cloudInitNoCloud` Secret 생성·회수 |
| `SA/ark-system/ark-control-plane` | `Role/flux-system/ark-flux-kustomization-reader` | `kustomize.toolkit.fluxcd.io`: `kustomizations` | `get, list, watch`; `patch` on `resourceNames: ["ark-tenants", "ark-storage-infra", "ark-storage-clusters"]` | 스토리지 Git 커밋 즉시 재조정 (`ark-static-infra` 제외) |
| `SA/ark-system/ark-control-plane` | `Role/ark-images/ark-images-manager` | `cdi.kubevirt.io`: `datavolumes`, `datasources`<br>`upload.cdi.kubevirt.io`: `uploadtokenrequests`<br>`""`: `persistentvolumeclaims`, `configmaps` | `get, list, watch, create, update, patch, delete` (`uploadtokenrequests`는 `create`) | 골든 이미지 청크 업로드·고정 IP URL 인제스트·OCI 카탈로그 |
| `SA/ark-system/ark-control-plane` | `Role/cdi/ark-cdi-ca-reader` | `""`: `configmaps`, `secrets` | `get` on `resourceNames: ["cdi-uploadproxy-signer-bundle"]` | `cdi-uploadproxy` 내부 TLS CA 검증 |
| `SA/ark-system/ark-control-plane` | `Role/democratic-csi/ark-democratic-csi-secrets` | `""`: `secrets` | `get, create, update, patch, delete` | iSCSI 드라이버 설정 시크릿 격리 저장 |

---

## 8. `everystate@0.4.6` TLA+ 정형 검증 결과 (r2)

실행 환경: `everystate@0.4.6` (Rust 멀티워커 BFS 엔진, `-workers auto`, 두 스위트 모두 목표 `< 2M` 고유 상태 내에서 전수 도달 상태 탐색 완료).

### 8.1 모델 검증 요약표 (전수 검증 Exit `0` + `conform` 6종 Exit `0` + 음성 변이 `12 / 12` Exit `12`)

| 명세 파일 | 검증 불변식 수 | 생성 상태 수 (Transitions) | 고유 상태 수 (Distinct States) | 탐색 깊이 (Depth) | 소요 시간 | 종료 코드 | `conform` 트레이스 검증 |
| :--- | :---: | ---: | ---: | :---: | :---: | :---: | :--- |
| **[ImageLifecycle.tla](../specs/tla/ImageLifecycle.tla)** ([.cfg](../specs/tla/ImageLifecycle.cfg)) | **13개** | `9,609,782` | **`1,292,175`** | `26` | `4s` | **`0` (PASS)** | 3종 전체 Exit `0` (`11`, `8`, `14` obs) |
| **[StorageDay2.tla](../specs/tla/StorageDay2.tla)** ([.cfg](../specs/tla/StorageDay2.cfg)) | **13개** | `9,935,022` | **`849,451`** | `28` | `6s` | **`0` (PASS)** | 3종 전체 Exit `0` (`21`, `14`, `12` obs) |

### 8.2 음성 변이(Negative Mutation) 버그 검출 증명 (`12 / 12` Exit `12`)

| 대상 명세 | 변이 ID 및 주입한 결함 (Plumb Review r1 지적 대응) | 검출된 위반 불변식 | 반례 상태 수 | 종료 코드 |
| :--- | :--- | :--- | :---: | :---: |
| `ImageLifecycle.tla` | **IMUT-1 (Finding #3)**: `LaunchVmWithoutCloudInit`에서 승인된 컨트롤러 SA 검증 제거 (`system:authenticated` 테넌트 SA 직접 클론 허용) | `LeastPrivilegeCloneRBAC` | `5` | **`12`** |
| `ImageLifecycle.tla` | **IMUT-2 (Finding #4)**: `ConnectOrRedirectUrlHop`에서 홉별 SSRF/DNS 리바인딩 재검증 제거 (`PublicHTTPS` 통과 후 2번째 홉에서 `169.254.169.254` 연결) | `NoBlockedTargetEverDialed` | `3` | **`12`** |
| `ImageLifecycle.tla` | **IMUT-3 (Finding #5)**: `UploadImageChunk`에서 `seq = chunkSeq[i]` 연속 순서 검증 제거 (순서 역전·재전송 청크 수락) | `OrderedBoundedChunkUpload` | `3` | **`12`** |
| `ImageLifecycle.tla` | **IMUT-4 (Finding #7a)**: `PrepareCloudInitSecret`이 기존 참조 중인 Secret 버전을 제자리 덮어쓴 뒤 Git 커밋 실패 (미승인 설정 노출) | `NoUnapprovedCloudInitExposed` | `5` | **`12`** |
| `ImageLifecycle.tla` | **IMUT-5 (Finding #7b)**: `GcUnreferencedCloudInitSecret`이 Git 참조만 확인하고 라이브 VM이 아직 사용 중인 이전 버전(`v1`)을 조기 삭제 | `NoReferencedSecretDeleted` | `7` | **`12`** |
| `ImageLifecycle.tla` | **IMUT-6**: `AbortImageUpload` 시 미완성 `DataVolume`/PVC 정리 누락 (고아 볼륨 누수) | `NoOrphanUploadOrFailedVolumes` | `3` | **`12`** |
| `StorageDay2.tla` | **SMUT-1 (Finding #1)**: `FinalizeDeletePool`에서 라이브 `StorageClass` 펜스 및 펜스 후 PVC `0`건 재검증 생략 (드레인 중 외부 바인딩된 PVC의 풀 삭제) | `ActivePVCsBlockDeleteAndSuspend` | `7` | **`12`** |
| `StorageDay2.tla` | **SMUT-2 (Finding #2a)**: `ProvisionDiskForLonghorn`이 라이브 `ProbeNodeDisks` 재검증 없이 15초 캐시와 `/dev/sdb` 슬롯명만 믿고 핫스왑된 외부 디스크 포맷 | `ForeignOrSwappedDiskNeverWiped` | `2` | **`12`** |
| `StorageDay2.tla` | **SMUT-3 (Finding #2b)**: `ReportNodeDisks`에서 `podNode = targetNode` 노드 귀속 검증 제거 (노드 `n2` 프로브가 노드 `n1` 인벤토리 위변조) | `PerNodeProbeIsolation` | `2` | **`12`** |
| `StorageDay2.tla` | **SMUT-4 (Finding #6)**: `StartArkAllocation`이 기본 풀 전환 과도기에 명시적 클래스 대신 빈 기본값(`storageClassName: ""`) 방출 | `NewArkPVCsAlwaysExplicitClass` | `2` | **`12`** |
| `StorageDay2.tla` | **SMUT-5**: `ReconcileStage1Bootstrap`에서 `IfNotPresent` 가드 제거 (24시간 주기 Stage 1 재조정이 Day-2 기본 풀 덮어씀) | `LiveDefaultConvergedWhenSynced` | `7` | **`12`** |
| `StorageDay2.tla` | **SMUT-6**: `ReconcileStorageClusters`에서 `crdInstalled["rook-ceph"]` 선행 조건 제거 (단일 `./storage` Kustomization CRD 데드락 재현) | `CephClusterNeverAppliesBeforeCRD` | `3` | **`12`** |

### 8.3 재현 명령어
```bash
cd specs/tla
bunx everystate@0.4.6 -workers auto ImageLifecycle.tla
bunx everystate@0.4.6 -workers auto StorageDay2.tla
for tr in traces/image_*.ndjson; do bunx everystate@0.4.6 conform -trace "$tr" ImageLifecycle.tla; done
for tr in traces/storage_*.ndjson; do bunx everystate@0.4.6 conform -trace "$tr" StorageDay2.tla; done
```

---

## 9. 저장소별 구현 분할 계획 (`1 Task = 1 PR`) 및 실클러스터 E2E 게이트

1. **PR 1 — `ark-planning` (`Phase 6 r2 spec & TLA+ suites`)**:
   - 본 설계서(`docs/phase6-glance-day2-storage.md`) 및 `specs/tla/{ImageLifecycle,StorageDay2}.{tla,cfg}`, `specs/tla/traces/{image_01..03,storage_01..03}.ndjson` 갱신 반영 및 CI `everystate@0.4.6` 통과.
2. **PR 2 — `ark-proto` (`v0.4.0 r2 additive contracts`, `d8da3ee`)**:
   - `common.proto`, `workload.proto`(`CloudInitInput` / `CloudInitReference`), `storage.proto`(`draining = 12`), `image.proto`(청크 업로드·완료·취소 RPC), `storage_admin.proto`(`force` 예약 제거, `WatchNodeDisks`, `NodeDiskProbeService`) 확정 스텁 배포.
3. **PR 3 — `ark-os-image` (`Stage 1/2/3 Flux ownership split, PSA, least-privilege ark-images RBAC, zero-write ark-disk-probe, CDI NetworkPolicy`)**:
   - Stage 1: 4개 CSI `Namespace` `privileged` PSA 추가, 4개 대기 `HelmRelease` 제거(`state.git` 이관), `StorageClass/local-path` & `ConfigMap/local-path-config`에 `ssa: IfNotPresent` + `prune: disabled` 부여.
   - Stage 2: `ark-images.yaml`(`Namespace/ark-images` + 3개 승인 SA 전용 `RoleBinding/allow-tenant-clones` + CDI 이그레스 차단 `NetworkPolicy`) 추가.
   - Stage 3: `receiver.yaml`에 `ark-storage-infra` & `ark-storage-clusters` 추가, `ark-core.yaml`에 K8s 쓰기 RBAC `0`개인 투영 토큰 기반 `DaemonSet/ark-disk-probe` 및 `TokenReview`/파드 귀속 검증 RBAC 추가, `pkg/dagverify` 최소 권한 RBAC 검증 규칙 동기화.
4. **PR 4 — `ark-control-plane` (`Validator fix + chunked ImageService + pinned-IP URL importer + versioned immutable cloud-init + 2-phase pool drain + NodeDiskProbeService + conform tests`)**:
   - `Validator` `vpcExistsForTenant`/`subnetExistsForTenant` 수정 및 모든 Ark 생성 PVC/DataVolume 명시적 `storageClassName` 고정.
   - `pkg/images`: ConnectRPC 청크 업로드(`UploadImageChunk` 순서·크기·`io.Pipe()` `64 KiB` 중계), 고정 IP `DialContext` + 5홉 `CheckRedirect` URL 인제스트(`source.http` 무방출), 불변 버전 `Secret/<tenant>/<vm>-cloudinit-<ver>` 생성 및 무참조 버전 전용 GC.
   - `pkg/storageadmin`: 2단계 무강제 풀 드레인(`BeginDrainPool -> 라이브 StorageClass 펜스 -> 비캐시 0-PVC 재검증 -> 커밋/복귀`), `NodeDiskProbeService`(`TokenReview` + `pod.Spec.NodeName` 격리 보고 + `ProbeNodeDisks` 적용 직전 라이브 재검증), `stable_id` + `expected_size_bytes` 기반 Talos CEL 및 Rook `by-id` 렌더러, Go `conform` 테스트.
5. **PR 5 — `ark-web-console` (`nginx UploadImageChunk route + NetworksView ovn-cluster fix + Images Catalog + CloudInitInput + Storage Stage 1/2 UI`)**:
   - `nginx/default.conf.template`에 `location = /ark.v1.ImageService/UploadImageChunk` (`client_max_body_size 5m`, `proxy_request_buffering off`) 추가.
   - `NetworksView.tsx` `"ovn-cluster"` 기본값 및 Target VPC 드롭다운 수정, `ImagesView`(4 MiB 청크 업로드·진행률·취소, URL 카탈로그 임포트, OCI 프리셋), `CreateWorkloadDrawer`(카탈로그 선택 + `CloudInitInput`), `StorageView`(드레인 상태 표시·무강제 삭제·`WatchNodeDisks` 실시간 `stable_id` HCI 확장) 구현.
6. **Live E2E Verification Gate (`VM 2072 ark-lab-01`, `https://192.168.200.72:30443`)**:
   - VM `2072` 최신 빌드 배포 후 (1) `kubectl auth can-i`로 3개 승인 SA 외 테넌트 SA 클론 거부 확인, (2) `ovn-cluster` 서브넷 + 불변 버전 `cloud-init` VM 실제 `Running` 부팅 및 Secret 회전/GC 확인, (3) 청크 업로드·URL 임포트(리다이렉트/메타데이터 차단 포함)·OCI 등록 검증, (4) 기본 풀 전환 과도기 명시적 클래스 바인딩·2단계 풀 드레인 삭제·보조 빈 디스크 `stable_id` 라이브 HCI 확장 검증.

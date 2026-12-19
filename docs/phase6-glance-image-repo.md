# Ark Cloud OS Phase 6 (`v0.4.0`) 아키텍처 및 계약 명세서 — Part A: 내부 이미지 저장소 (Glance) & 라이브 `Provisioning` 고착 수정

- **문서 경로**: `docs/phase6-glance-image-repo.md`
- **계약 기준 커밋 (`ark-proto#2` `main` 머지 동결)**: `713f48c` (PR r2 `d8da3ee`, `proto/ark/v1/{common,image,workload}.proto` — `.proto` 무수정 동결)
- **정형 검증 아티팩트**:
  - [ImageLifecycle.tla](../specs/tla/ImageLifecycle.tla) / [ImageLifecycle.cfg](../specs/tla/ImageLifecycle.cfg)
  - 샘플 `conform` 트레이스 4종: [image_01_upload_stream_and_vm_clone.ndjson](../specs/tla/traces/image_01_upload_stream_and_vm_clone.ndjson), [image_02_disconnect_cleanup_and_oci_launch.ndjson](../specs/tla/traces/image_02_disconnect_cleanup_and_oci_launch.ndjson), [image_03_lan_url_import_and_safe_delete.ndjson](../specs/tla/traces/image_03_lan_url_import_and_safe_delete.ndjson), [image_04_clone_reservation_restart_recovery_and_ref_handoff.ndjson](../specs/tla/traces/image_04_clone_reservation_restart_recovery_and_ref_handoff.ndjson)
  - 트레이스·음성 변이 검증기: [image_lifecycle.mjs](../scripts/tla/checks/image_lifecycle.mjs)
- **분할 범위 안내**: Day-2 스토리지 Stage 1(외부 스토리지·로컬 경로·기본 풀 전환·풀 드레인) 및 Stage 2(HCI 노드 빈 디스크 확장·Longhorn/Rook-Ceph) 명세와 `StorageDay2.tla`는 3라운드 분할 규칙에 따라 별도 PR(`docs/phase6-day2-storage.md`)로 분리 관리한다.
- **작성자**: Keel Architect (`ark` 구조·계약·경계 설계 & `everystate@0.4.6` TLA+ 모델 검증)
- **기준 베이스라인 (`v0.3.2` on `origin/main`)**:
  - `ark-os-image` (`Talos v1.9.5`, `Kubernetes v1.32.3`, `Flux v2.5.1`, `Kube-OVN v1.13.15`, `KubeVirt v1.4.0`, `CDI v1.61.0`)
  - `ark-control-plane` (`v0.3.2`, `GOMEMLIMIT=48MiB` / Pod limit `64Mi`, `ClusterSyncer`, `GitEngine` + `FluxNotifier`)
  - `ark-proto` (`v0.3.2` 호환 `v0.4.0` 가산 계약, `buf lint` & `buf breaking` `FILE` 호환 필수)
  - `ark-web-console` (`v0.3.2`, nginx `:8443` reverse proxy + Zero-Green React/TS UI)
- **실클러스터 E2E 검증 타겟**: 격리 랩 VM `2072` (`ark-lab-01`, `https://192.168.200.72:30443`, `admin`/`admin`)

---

## 1. 핵심 요약 및 구조 설계 후보 비교 (`poteto-mode`)

**전용 `ark-images` 네임스페이스의 계약 우선(Contract-First) 청크 업로드·고정 IP URL 인제스트 CDI 카탈로그와 `VirtualMachine` 불변 버전 `cloudInitNoCloud` Secret 프로토콜을 결합해 Glance형 내부 이미지 저장소를 구축하고, 동시에 `NetworksView`의 미존재 `"vpc-prod"` 폴백과 `Validator`의 미존재 VPC·서브넷 통과 버그를 교정해 라이브 VM `Provisioning` 고착을 근본 제거한다.**

### 1.1 핵심 경계별 아키텍처 후보 대조 및 채택 근거 — 내부 이미지 저장소(`ark-images`) 인제스트 및 상태 소유권 모델

- **후보 A1 (채택: `ark-images` K8s/CDI 런타임 실행 + 계약 우선 ConnectRPC 청크 스트리밍 + 컨트롤 플레인 고정 IP URL 인제스트)**:
  - 모든 골든 이미지(`Upload` 및 `URL` 공통)는 `ark-images` 네임스페이스에 **`source.upload` CDI `DataVolume`**(`cdi.kubevirt.io/storage.bind.immediate.requested: "true"` + 명시적 `storageClassName`)과 `DataSource`로만 생성하며, **CDI `source.http` 직접 다운로드는 전면 금지**한다.
  - 브라우저 파일 업로드는 별도 비규격 REST 경로 대신 `ark-proto`에 정의된 **`ImageService.{InitImageUpload, UploadImageChunk, CompleteImageUpload, AbortImageUpload}`** ConnectRPC 절차로만 전송한다. 컨트롤 플레인이 세션 토큰·연속 `sequence_number`·`byte_offset`·청크 크기 상한(`max_chunk_bytes = 4 MiB`)·`36 KiB` 매직 바이트를 검증한 뒤 `io.Pipe()`와 `64 KiB` 고정 버퍼로 `cdi-uploadproxy`(`/v1beta1/upload`)에 중계하며, 취소·타임아웃 시 미완성 `DataVolume`/`PVC`를 즉시 회수한다.
  - URL 임포트(`CreateImageFromUrl`) 역시 `ark-control-plane` 내부에서 커스텀 `DialContext`(DNS 해석 결과 전수 Tier 0/1 검증 후 **검증된 IP 리터럴로 직접 연결**)와 `CheckRedirect`(최대 5홉, 매 홉 스킴·호스트·포트·고정 IP 재검증)를 거쳐 `cdi-uploadproxy`로 스트리밍함으로써 DNS 리바인딩·리다이렉트 SSRF·CDI 직접 우회 경로를 원천 차단한다.
- **후보 A2 (기각: `state.git/images/`에 `DataVolume` YAML을 커밋하거나 CDI `source.http`에 URL 직접 위임)**:
  - Flux 비동기 적용 대기 때문에 `UploadReady` + `UploadTokenRequest` 동기 파이프라인이 성립하지 않으며, 업로드 중단 시 Flux가 삭제된 미완성 `DataVolume`을 되살리는 레이스가 발생한다. 또한 CDI `cdi-importer` 파드에 `source.http`를 위임하면 컨트롤 플레인 검증 직후 DNS 리바인딩이나 `302` 리다이렉트로 `169.254.169.254` 또는 클러스터 내부 대역이 뚫린다 (`ImageLifecycle.tla` `NoBlockedTargetEverDialed` 불변식으로 입증).

| 평가 항목 | 후보 A1 (계약 우선 청크 RPC + 고정 IP `cdi-uploadproxy` 인제스트) | 후보 A2 (`state.git` `DataVolume` / CDI `source.http` 위임) |
| :--- | :---: | :---: |
| `ark-proto` 단일 계약 기반 타입 안전 청크 전송·완료·취소 | ✓ | — |
| 다중 홉 리다이렉트 및 DNS 리바인딩 SSRF 원천 차단 | ✓ | — |
| 업로드 중단·타임아웃 시 고아 `DataVolume`/스크래치 PVC 즉시 제거 | ✓ | — |
| `ark-control-plane` 재시작 시 카탈로그 100% 무손실 복원 (`ark-images` Watch) | ✓ | ✓ |
| `GOMEMLIMIT=48MiB` 환경에서 수십 GiB 이미지 저메모리 스트리밍 | ✓ | — |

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
2. **`ark-control-plane/pkg/validator/validator.go` & `pkg/server/handlers.go` & `pkg/k8s/informer.go`**:
   - 존재성 검증 헬퍼 2종(`vpcExistsForTenant`, `subnetExistsForTenant`)을 추가한다:
     - `adapters.IsSharedVpcName(vpcID)`(`"ovn-cluster"`)이면 `(true, "")`.
     - 스테이징 오버레이(`ov`) 및 `v.store.GetVpc("", vpcID)`에서 테넌트 소유 여부를 확인하고, 미존재 시 **`VPC_NOT_FOUND`**, 타 테넌트 소유 시 **`OWNER_CONFLICT`**로 즉시 거부한다.
     - `preflightWorkload` 및 `preflightFloatingIP`에서 자동 IPAM(`ip_address == ""`)을 포함한 모든 NIC의 `subnet_id`에 대해 `subnetExistsForTenant`를 강제해 미존재 서브넷(`SUBNET_NOT_FOUND`)을 차단하고, `CreateSubnet` 직접 RPC 핸들러도 동일 `Validator` 경로를 거치도록 통일한다.
3. **기존 고착 서브넷·VM(`prod-core/test`) 진단·차단·복구 절차**:
   - **`Informer` 거짓 `Synced` 제거 (`pkg/k8s/informer.go`)**: `onSubnetUpsert`가 `Synced: true`를 무조건 하드코딩하지 않도록 수정한다. Kube-OVN `Subnet.status.conditions`에서 `Ready == "True"`를 판독하고 스토어 내 상위 `spec.vpc` 존재 여부를 대조하여, 미존재 VPC를 가리키는 깨진 서브넷(`Subnet/test`, `spec.vpc: "vpc-prod"`)은 **`Synced: false`** 및 진단 사유 **`PARENT_VPC_NOT_FOUND`** / **`SUBNET_NOT_READY`**로 표시한다.
   - **기존 깨진 서브넷의 연쇄 상위 VPC 차단 (`Validator.subnetExistsForTenant`)**: 서브넷 존재성과 테넌트 소유권뿐 아니라 **상위 `subnet.VpcId`에 대한 연쇄 `vpcExistsForTenant(tenant, subnet.VpcId)` 검사**까지 함께 수행한다. 이미 클러스터에 남아 있는 잘못된 서브넷에 새 VM이나 Floating IP를 연결하려는 시도는 **`SUBNET_PARENT_VPC_NOT_FOUND`**로 즉시 차단된다.
   - **기생성 고착 VM `prod-core/test` 런북 복구 절차 (동일 VM `Running` 전환 검증)**:
     1. **진단**: `Subnet/test`의 `Synced: false`(`PARENT_VPC_NOT_FOUND`)와 `virt-launcher-test` 파드의 `Init:0/2` CNI 대기 상태를 확인한다.
     2. **서브넷 교정 (`spec.vpc` 불변성 대응)**: Kube-OVN `Subnet.spec.vpc` 필드는 생성 후 제자리 변경이 불가능하므로 `Subnet/test`를 GitOps(`state.git`)에서 `"ovn-cluster"`를 가리키도록 교체·재생성하여 `kube-ovn-controller`가 OVN 논리 스위치 `test`를 생성하고 `Subnet/test`가 `Ready=True`(`Synced: true`)에 도달하게 한다.
     3. **동일 VM 복구 확인**: 기존 **`VirtualMachine/prod-core/test`를 재시작/재조정**(`virt-launcher-test` 파드 재생성)하여 새 서브넷으로 우회하지 않고도 **원래 고착되었던 `prod-core/test` VM 자체가 `Provisioning -> Running`으로 전환되고 Git 반영 `Activity`가 `ACTIVITY_STATUS_APPLIED`로 수렴하며 동일 VM 런타임 상태가 `Running`으로 전환됨**을 확인한다.

---

## 3. `ark-proto` `v0.4.0` 확정 가산 계약 (`ark-proto#2` `main` `713f48c` / PR `d8da3ee` 원문 100% 일치 · 동결)

> [!IMPORTANT]
> 아래 계약은 `buf lint`(`STANDARD`), `buf breaking --against '.git#branch=origin/main'`(`FILE`), Go 계약 테스트, TypeScript `tsc --noEmit` 및 교차 리뷰(`ship`)를 통과해 `ark-proto` `main`(`713f48c`, PR `d8da3ee`)에 머지된 동결 확정본 중 이미지 저장소·워크로드 부팅 관련 원문이다. `.proto` 수정은 금지되며, 모든 구현(`ark-control-plane`, `ark-web-console`)은 별도 비규격 REST 엔드포인트 없이 이 Protobuf/ConnectRPC 계약만 사용한다.

### 3.1 `proto/ark/v1/common.proto` — `ActionType` 이미지 감사 이벤트 enum 가산 항목

```protobuf
  ACTION_TYPE_CREATE_IMAGE = 21;
  ACTION_TYPE_DELETE_IMAGE = 22;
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

### 3.3 `proto/ark/v1/image.proto` (확정 원문 — 계약 우선 청크 전송 · 완료 · 취소 RPC)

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
   - `system:authenticated`나 `system:serviceaccounts` 같은 와일드카드 그룹은 절대 바인딩하지 않는다. 임의의 미관리 주체나 서비스 계정이 `ark-images`의 `datavolumes/source`를 직접 복제할 수 있으면 `ark-control-plane`의 `IMAGE_STATUS_READY` 사전 검사와 Section 4.3의 **`ImageCloneReservationLock`** 기반 삭제·복제 예약 직렬화(`active_clones`)를 우회할 수 있기 때문이다.
   - 단, KubeVirt `virtualmachine-validator.kubevirt.io`(`vms-admitter.go`)는 교차 네임스페이스 `dataVolumeTemplates[].spec.sourceRef`(`DataSource`)를 검증할 때 별도 게스트 `ServiceAccount` 볼륨이 없으면 **`system:serviceaccount:<vm-namespace>:default`**의 `ark-images` 내 `cdi.kubevirt.io/datavolumes/source` `create` 권한을 `SubjectAccessReview`로 검사한다.
   - 이에 따라 부트스트랩 `ark-os-image/bootstrap/stage-2-kubevirt/ark-images.yaml`은 **오직 승인된 4개 `ServiceAccount`만** `RoleBinding/ark-images/allow-tenant-clones`에 바인딩한다(`kubevirt/kubevirt-controller` 실제 파드 SA + `flux-system/kustomize-controller` + `ark-system/ark-control-plane` + 기본 테넌트/신규 테넌트 폴백 드라이런용 `default/default`):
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
         name: kubevirt-controller
         namespace: kubevirt
       - kind: ServiceAccount
         name: kustomize-controller
         namespace: flux-system
       - kind: ServiceAccount
         name: ark-control-plane
         namespace: ark-system
       - kind: ServiceAccount
         name: default
         namespace: default
     ```
   - **관리 테넌트별 명시적 GitOps `RoleBinding`**: `ark-control-plane`은 `maybePrependNamespaceOp`와 기동 시 `BootstrapManagedTenantPolicies`에서 제외 네임스페이스(`default`·`ark-images`·시스템 NS)를 제외한 각 관리 테넌트마다 `tenants/<tenant>/cdi-clone-rbac.yaml`(`apiVersion: rbac.authorization.k8s.io/v1`, `RoleBinding/ark-images/ark-cdi-clone-<tenant>`, `roleRef: ClusterRole/ark-cdi-image-cloner`, 단일 주체 `ServiceAccount <tenant>/default`, `kustomize.toolkit.fluxcd.io/prune: disabled`)을 발행해 Flux `Kustomization/ark-tenants`로 적용한다. 생성·파싱 양쪽에서 `ark-images`를 포함해 제외 네임스페이스를 거부하고 `apiVersion` 및 `prune: disabled`를 강제한다. 미관리/시스템/이미지 네임스페이스(`kube-system`, `ark-images` 등)는 계속 클론 권한 `no`를 유지하며, 추가 `ark-control-plane` RBAC는 필요 없다.
   - **관리 테넌트 해제(Offboarding) 시 클론 RBAC 회수 절차 및 검증**: `prune: disabled`는 타임머신 롤백이나 일시적 워크로드 삭제 시 실행 중인 VM 및 진행 중인 복제 보호를 위해 유지한다. 따라서 관리 해제 시 Git 파일만 삭제하면 `RoleBinding/ark-images/ark-cdi-clone-<tenant>`가 클러스터에 잔존하여 같은 이름의 네임스페이스가 재생성될 때 `default` SA에 클론 권한이 다시 부여될 수 있다. 테넌트 관리 해제 시 반드시 다음 순서로 회수한다:
     1. 해당 테넌트의 모든 워크로드·`DataVolume`을 삭제하고 진행 중인 복제가 `0`건인지 확인한다.
     2. `state.git`에서 `tenants/<tenant>/`(`tenants/<tenant>/cdi-clone-rbac.yaml` 포함)를 제거하고 `Kustomization/ark-tenants`가 새 커밋을 조정 완료하여 Flux가 바인딩을 재적용하지 않도록 확인한다.
     3. `ark-images` 네임스페이스의 라이브 `RoleBinding`을 명시적으로 삭제한다: `kubectl delete rolebinding -n ark-images ark-cdi-clone-<tenant> --ignore-not-found` (네임스페이스 자체를 폐기하는 경우 함께 삭제).
     4. 동일 이름 네임스페이스를 재생성하기 전에 반드시 회수 완료를 검증한다: `kubectl get rolebinding -n ark-images ark-cdi-clone-<tenant>`가 `NotFound`를 반환하고, `kubectl auth can-i create datavolumes.cdi.kubevirt.io --subresource=source -n ark-images --as=system:serviceaccount:<tenant>:default`가 **`no`**여야 한다.
   - `ServerSideDryRunner` 검증 시 테넌트 네임스페이스의 `VirtualMachine` 생성 권한은 기존처럼 요청자 Impersonation으로 검증하되, 교차 네임스페이스 `DataSource` 참조 가능 여부는 `ark-control-plane` 카탈로그 상태(`IMAGE_STATUS_READY`)와 위 명시적 `ServiceAccount` 바인딩으로 통과시킨다.
   - **필수 RBAC 단위 테스트 및 라이브 클러스터 검증 게이트**:
     - 매니페스트 정적 단위 테스트(`pkg/dagverify`): `allow-tenant-clones`의 `subjects`가 정확히 위 4개 `ServiceAccount`와 일치하고 `Group`(`system:authenticated`, `system:serviceaccounts`)이 `0`개인지 검증한다.
     - `ark-control-plane` 소유권 단위 테스트(`pkg/adapters`): `tenants/<tenant>/cdi-clone-rbac.yaml`이 `apiVersion: rbac.authorization.k8s.io/v1`, `metadata.namespace: ark-images`, `metadata.name: ark-cdi-clone-<tenant>`, `ark.cloud/tenant: <tenant>`, `kustomize.toolkit.fluxcd.io/prune: disabled`, 단일 `ServiceAccount <tenant>/default`(`apiGroup` 없음)만 허용하고 제외 네임스페이스(`default`·`ark-images`·시스템 NS)/잘못된 `apiVersion`/누락·변조 `prune`/Group/추가 주체/변조를 거부하는지 검증한다.
     - 라이브 클러스터 `kubectl auth can-i` 검증 매트릭스:
       - `kubectl auth can-i create datavolumes.cdi.kubevirt.io --subresource=source -n ark-images --as=system:serviceaccount:kubevirt:kubevirt-controller` → **`yes`**
       - `kubectl auth can-i create datavolumes.cdi.kubevirt.io --subresource=source -n ark-images --as=system:serviceaccount:flux-system:kustomize-controller` → **`yes`**
       - `kubectl auth can-i create datavolumes.cdi.kubevirt.io --subresource=source -n ark-images --as=system:serviceaccount:ark-system:ark-control-plane` → **`yes`**
       - `kubectl auth can-i create datavolumes.cdi.kubevirt.io --subresource=source -n ark-images --as=system:serviceaccount:default:default` → **`yes`**
       - `kubectl auth can-i create datavolumes.cdi.kubevirt.io --subresource=source -n ark-images --as=system:serviceaccount:prod-core:default` (관리 테넌트 `cdi-clone-rbac.yaml` 적용 후) → **`yes`**
       - `kubectl auth can-i create datavolumes.cdi.kubevirt.io --subresource=source -n ark-images --as=system:serviceaccount:ark-images:default` → **`no`**
       - `kubectl auth can-i create datavolumes.cdi.kubevirt.io --subresource=source -n ark-images --as=system:serviceaccount:unmanaged-ns:default` → **`no`**
       - `kubectl auth can-i create datavolumes.cdi.kubevirt.io --subresource=source -n ark-images --as=system:serviceaccount:<decommissioned-tenant>:default` (관리 해제 및 `RoleBinding` 회수 후) → **`no`**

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
     - `const GiB uint64 = 1 << 30`, `max_upload_bytes` (기본 `32 GiB`), `max_chunk_bytes = 4,194,304` (`4 MiB`), 세션 유휴 만료 `expires_at = now + 15m`(청크 수신 시 슬라이딩 갱신), 암호학적 랜덤 `upload_session_token`을 발급한다.
     - 할당 PVC 크기 계산 및 용량·오버플로 가드: `pvcGiB = max(req.VirtualDiskGib, ceil(float64(req.ExpectedSizeBytes)*1.15 / float64(1<<30)), 1)`를 산출한 뒤, **반드시 `pvcGiB <= maxPvcGiB` 용량 상한과 곱셈 오버플로 가드(`pvcGiB <= math.MaxUint64 / (1 << 30)`)를 먼저 검증**한다(초과 또는 오버플로 시 **`INVALID_ARGUMENT: DISK_SIZE_OVERFLOW`**로 즉시 거부). 검증을 통과하면 바이트 단위 상한 `maxVirtualBytes = pvcGiB * (1 << 30)`을 확정한다.
  2. **`UploadImageChunk` (`OrderedBoundedChunkUpload`)**:
     - 세션별 배타적 뮤텍스 아래에서 (a) 토큰 유효성·만료·요청자 바인딩, (b) **`req.SequenceNumber == session.nextSeq`** (순서 역전·누락·재전송 청크 즉시 `INVALID_ARGUMENT: CHUNK_SEQUENCE_MISMATCH` 거부), (c) **`req.ByteOffset == session.bytesReceived`** (`CHUNK_OFFSET_MISMATCH` 거부), (d) `0 < len(req.Data) <= max_chunk_bytes` 및 누적 바이트 상한을 검증한다.
     - 최초 청크(`sequence_number == 0`, 또는 초기 `36 KiB` 헤더 누적 시점)에서 동시 업로드 세마포어(`maxUploadSlots = 2`)를 획득하고 포맷 매직 바이트와 QEMU QCOW2 규격(offset `24..31` Big-Endian `uint64`, 단위: **바이트**)의 **`virtualSizeBytes`**를 판독한다. 앞서 상한·오버플로 검사를 마친 `maxVirtualBytes = pvcGiB * (1 << 30)`과 동일 바이트 단위로 비교하여 **`virtualSizeBytes <= pvcGiB * (1 << 30)`**을 강제한다(초과 시 `VIRTUAL_SIZE_EXCEEDS_DISK`로 즉시 중단·정리).
     - **고정 경계 단위 테스트 (`10 GiB` PVC 기준, `maxVirtualBytes = 10,737,418,240`)**:
       - `virtualSizeBytes = 10,737,418,239` (`10 GiB - 1 B`) → **허용 (`ALLOW`)**
       - `virtualSizeBytes = 10,737,418,240` (`10 GiB + 0 B`) → **허용 (`ALLOW`)**
       - `virtualSizeBytes = 10,737,418,241` (`10 GiB + 1 B`) → **거부 (`VIRTUAL_SIZE_EXCEEDS_DISK`)**
       - `pvcGiB > math.MaxUint64 / (1 << 30)` 또는 `pvcGiB > maxPvcGiB` → **거부 (`INVALID_ARGUMENT: DISK_SIZE_OVERFLOW`)**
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
  3. **심층 방어 `NetworkPolicy` (`ark-images`, `cdi` 및 모든 관리 테넌트 네임스페이스)**:
     - CDI `cdi-importer` 파드는 대상 PVC와 동일한 네임스페이스에 생성되므로, `ark-os-image/bootstrap/stage-2-kubevirt/ark-images.yaml`에 **`ark-images` 네임스페이스**와 `cdi` 네임스페이스 양쪽 모두 `NetworkPolicy/ark-cdi-importer-deny-egress`(`spec.podSelector.matchLabels: {"cdi.kubevirt.io": "importer"}`, `policyTypes: [Egress]`, `egress: []`)를 배포하고, `ark-control-plane`이 관리 테넌트 네임스페이스(`tenants/<tenant>/`)를 생성·갱신할 때마다 동일한 `cdi-importer-deny-egress.yaml`을 자동 방출해 CDI 직접 우회 경로를 네트워크 계층에서도 봉쇄한다.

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
     - **이미지 삭제·복제 예약 직렬화 및 재시작 복구 계약 (`ImageCloneReservationLock`)**:
       1. **단일 잠금 직렬화 (`images.Registry.mu`)**: `DeleteImage`와 VM 복제 예약(`ReserveClone(imageID, tenant, vmName)`)은 **동일한 이미지 레지스트리 뮤텍스(`images.Registry.mu`)**를 획득해 직렬화한다.
       2. **원자적 예약 (`ReserveClone`)**: 잠금 내부에서 `image.Status == IMAGE_STATUS_READY`(`!= IMAGE_STATUS_DELETING`, 미충족 시 `IMAGE_NOT_READY` 즉시 거부)를 재검증한 뒤 인메모리 예약 맵 **`inFlightCloneReservations[imageID]`**에 `(tenant, vmName)` 예약을 원자적으로 등록한다.
       3. **전 트랜잭션 구간 예약 유지 및 `defer` / 커밋 핸드오프**: 예약은 `DryRunAll`, 불변 `cloudInitNoCloud` Secret 준비, 그리고 `VirtualMachine`(`dataVolumeTemplates[].spec.sourceRef -> DataSource/ark-images/<imageID>`)의 `gitengine.Lease` 커밋이 끝날 때까지 유지한다. 실패·취소·패닉 시 `defer`에서 즉시 예약을 해제하며, **Git 커밋 성공 직후에는 인메모리 예약을 해제하기 전에 `state.git` `HEAD` 이미지 참조 인덱스를 먼저 갱신**해 Git 커밋과 Flux의 라이브 `DataVolume` 생성 사이에 보호 공백이 전혀 생기지 않도록 한다.
       4. **3중 참조 카운트 `0`건 확인 (`DeleteImage`)**: 동일 잠금 아래에서 `DeleteImage(imageID)`는 아래 **세 조건이 모두 `0`일 때만** `IMAGE_STATUS_DELETING`으로 전이한다(하나라도 존재하면 `FAILED_PRECONDITION: IMAGE_IN_USE` 거부):
          - (a) `inFlightCloneReservations[imageID] == 0`,
          - (b) `state.git` `HEAD`의 모든 `VirtualMachine` 매니페스트 중 `DataSource/ark-images/<imageID>` 참조 `0`건,
          - (c) 라이브 K8s 클러스터의 `VirtualMachine` / `DataVolume` 중 `ark-images/<imageID>` 참조 `0`건.
       5. **컨트롤 플레인 재시작 복구**: `ark-control-plane` 기동 시 `DeleteImage` RPC 핸들러를 활성화하기 **전에** 반드시 (a) `state.git` `HEAD`를 전수 스캔해 이미지 참조 인덱스를 재구축하고 (b) K8s 인포머 `WaitForCacheSync`를 완료한다. 이로써 Git에 커밋되었으나 Flux가 아직 `DataVolume`을 생성하지 않은 상태에서 컨트롤 플레인이 재시작되어도 `DeleteImage`가 해당 골든 이미지를 조기 삭제할 수 없다(`NoDeleteDuringActiveClone`).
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

## 5. Pillar 1 최소 권한 RBAC 명세 (`ark-images.yaml`, `deploy/k8s/rbac.yaml`)

> [!WARNING]
> 클러스터 전역 와일드카드(`*`), 전체 네임스페이스 임의 `secrets` 열람, `system:authenticated`/`system:serviceaccounts` 클론 바인딩은 절대 부여하지 않는다.

| 주체 (`ServiceAccount`) | 스코프 / 바인딩 | API Group & Resources | Verbs (`resourceNames` / 조건 제한) | 용도 |
| :--- | :--- | :--- | :--- | :--- |
| `SA/kubevirt/kubevirt-controller`<br>`SA/flux-system/kustomize-controller`<br>`SA/ark-system/ark-control-plane`<br>`SA/default/default` | `RoleBinding/ark-images/allow-tenant-clones` | `cdi.kubevirt.io`: `datavolumes/source` | `create` *(정적 부트스트랩 4개 SA 전용; 와일드카드 Group·`ark-images`·시스템·미관리 NS 전면 차단)* | 승인된 카탈로그 이미지 교차 네임스페이스 클론 (기본/컨트롤러) |
| `SA/<tenant>/default` | `RoleBinding/ark-images/ark-cdi-clone-<tenant>` (`tenants/<tenant>/cdi-clone-rbac.yaml`, `apiVersion: rbac.authorization.k8s.io/v1`, `prune: disabled`, `ark-control-plane#81` 발행) | `cdi.kubevirt.io`: `datavolumes/source` | `create` *(제외 NS `default`·`ark-images`·시스템 NS를 제외한 관리 테넌트별 단일 SA 1:1 바인딩; 관리 해제 시 Git 제거 후 `kubectl delete rolebinding -n ark-images ark-cdi-clone-<tenant>` 회수 및 `can-i == no` 검증 필수)* | KubeVirt 교차 네임스페이스 `DataSource` 검증 및 관리 테넌트 클론 |
| `SA/ark-system/ark-control-plane` | `ClusterRole/ark-cloudinit-secret-manager` (`ClusterRoleBinding` 금지) + 테넌트별 `RoleBinding/<tenant>/ark-cloudinit-secret-manager` (`tenants/<tenant>/cloudinit-rbac.yaml`, `default`는 `ark-images.yaml`·`rbac.yaml` 정적 바인딩) | `""`: `secrets` | `create, delete, get, list` *(불변 `immutable: true` `<vm>-cloudinit-<ver>` 생성 및 무참조 버전 GC 전용; `ClusterRole/ark-control-plane` 전역 `secrets` 권한 금지, `update`/`patch` 불필요)* | 버전별 불변 `cloudInitNoCloud` Secret 생성·회수 |
| `SA/ark-system/ark-control-plane` | `Role/ark-images/ark-images-manager` | `cdi.kubevirt.io`: `datavolumes`, `datasources`<br>`upload.cdi.kubevirt.io`: `uploadtokenrequests`<br>`""`: `persistentvolumeclaims`, `configmaps` | `get, list, watch, create, update, patch, delete` (`uploadtokenrequests`는 `create`) | 골든 이미지 청크 업로드·고정 IP URL 인제스트·OCI 카탈로그 관리 |
| `SA/ark-system/ark-control-plane` | `Role/cdi/ark-cdi-ca-reader` | `""`: `configmaps`, `secrets` | `get` on `resourceNames: ["cdi-uploadproxy-signer-bundle"]` | `cdi-uploadproxy` 내부 TLS CA 검증 |

---

## 6. `everystate@0.4.6` TLA+ 정형 검증 결과 (`ImageLifecycle.tla`)

실행 환경: `everystate@0.4.6` (Rust 멀티워커 BFS 엔진, `-workers auto`, 목표 `< 2M` 고유 상태 내에서 전수 도달 상태 탐색 완료).

### 6.1 모델 검증 요약표 (`Exit 0` + `conform` 4종 `Exit 0` + 음성 `conform` 4/4 거부 + 고정 변이 `5 / 5` `Exit 12`)

| 명세 파일 | 검증 불변식 수 | 생성 상태 수 (Transitions) | 고유 상태 수 (Distinct States) | 탐색 깊이 (Depth) | 소요 시간 | 종료 코드 | `conform` 트레이스 검증 |
| :--- | :---: | ---: | ---: | :---: | :---: | :---: | :--- |
| **[ImageLifecycle.tla](../specs/tla/ImageLifecycle.tla)** ([.cfg](../specs/tla/ImageLifecycle.cfg)) | **16개** | `12,098,169` | **`1,326,900`** | `26` | `5s` | **`0` (PASS)** | 4종 전체 Exit `0` (`13`, `9`, `18`, `16` obs) |

### 6.2 고정 음성 변이 및 음성 트레이스 검출 (`scripts/tla/checks/image_lifecycle.mjs`)

| 대상 명세 | 변이 ID 및 주입한 결함 | 검출된 위반 불변식 | 종료 코드 |
| :--- | :--- | :--- | :---: |
| `ImageLifecycle.tla` | **IMUT-1**: `UploadImageChunk`에서 `seq = chunkSeq[i]` 연속 순서 검증 제거 | `OrderedBoundedChunkUpload` | **`12`** |
| `ImageLifecycle.tla` | **IMUT-2**: `BeginDeleteImage`에서 인메모리 예약 `cloneReserved[v] # i` 검사 제거 | `NoDeleteDuringActiveClone` | **`12`** |
| `ImageLifecycle.tla` | **IMUT-3**: `BeginDeleteImage`에서 `state.git` `HEAD` 참조 `vmGitImage[v] # i` 검사 제거 | `NoDeleteDuringActiveClone` | **`12`** |
| `ImageLifecycle.tla` | **IMUT-4**: `BeginDeleteImage`에서 라이브 K8s 참조 `vmLiveImage[v] # i` 검사 제거 | `NoDeleteDuringActiveClone` | **`12`** |
| `ImageLifecycle.tla` | **IMUT-5**: `BeginDeleteImage`에서 재시작 복구 가드 `~ctrlRecovering` 제거 | `NoDeleteStartedDuringRecovery` | **`12`** |

- 추가로 `scripts/tla/checks/image_lifecycle.mjs`는 `BeginDeleteImage("img1")`이 (1) `Running` VM(`vmGitImage="img1"`, `vmLiveImage="img1"`), (2) Git 삭제 후 라이브 VM 잔존(`vmLiveImage="img1"`), (3) `cloneReserved="img1"`, (4) `ctrlRecovering=true` 상태에서 실행될 때 `everystate conform`이 `4 / 4` 비정상 종료(거부)함을 검증한다.

### 6.3 재현 명령어
```bash
cd specs/tla
bunx everystate@0.4.6 -workers auto -config ImageLifecycle.cfg ImageLifecycle.tla
for tr in traces/image_*.ndjson; do bunx everystate@0.4.6 conform -config ImageLifecycle.cfg -trace "$tr" ImageLifecycle.tla; done
node ../../scripts/tla/checks/image_lifecycle.mjs
```

---

## 7. Part A 저장소별 구현 계획 (`1 Task = 1 PR`) 및 실클러스터 E2E 게이트

1. **`ark-planning` Split PR A (본 문서 · `ImageLifecycle` TLA+ 스위트)**:
   - `docs/phase6-glance-image-repo.md`, `specs/tla/ImageLifecycle.{tla,cfg}`, `specs/tla/traces/image_01..04.ndjson`, `scripts/tla/checks/image_lifecycle.mjs`, `specs/tla/manifest.json` (`15` suites / `81` traces) 반영 및 CI `everystate@0.4.6` 통과.
2. **`ark-proto` (`v0.4.0` 동결 계약 — `main` 머지 완료 `713f48c`)**:
   - `common.proto`, `workload.proto`(`CloudInitInput`/`CloudInitReference`), `image.proto`(청크 업로드·완료·취소 RPC) 동결 스텁 사용.
3. **`ark-os-image` (`ark-images.yaml` + `ark-images`/`cdi` 이그레스 차단 `NetworkPolicy` + `ClusterRole/ark-cloudinit-secret-manager`)**:
   - Stage 2 `ark-images.yaml`: `Namespace/ark-images` + 승인된 4개 SA 전용(`kubevirt/kubevirt-controller`, `flux-system/kustomize-controller`, `ark-system/ark-control-plane`, `default/default`) `RoleBinding/allow-tenant-clones` + `ark-images`/`cdi` 양쪽 `cdi-importer` 이그레스 차단 `NetworkPolicy` + `ClusterRole/ark-cloudinit-secret-manager`(`default` 네임스페이스 `RoleBinding` 전용), `pkg/dagverify` 정적 검증 추가.
4. **`ark-control-plane` (`Validator` 수정 + 청크 `ImageService` + 고정 IP URL 임포터 + 불변 버전 `cloud-init`)**:
   - `Validator` `vpcExistsForTenant`/`subnetExistsForTenant`(상위 VPC 연쇄 검사 포함) + `CreateSubnet` 통합 + `Informer` `Subnet` `Ready=True` 동기화 판독 + 모든 Ark 생성 PVC/DataVolume 명시적 `storageClassName` 고정.
   - `pkg/images`: ConnectRPC 청크 업로드(`UploadImageChunk` 순서·크기·`io.Pipe()` `64 KiB` 중계 + QCOW2 `10 GiB` `-1/0/+1` 바이트 경계 및 오버플로 단위 테스트), 고정 IP `DialContext` + 5홉 `CheckRedirect` URL 인제스트(`source.http` 무방출), `ImageCloneReservationLock` 동시성/재시작 복구 테스트, 불변 버전 `Secret/<tenant>/<vm>-cloudinit-<ver>` 생성 및 무참조 버전 전용 GC.
5. **`ark-web-console` (`nginx UploadImageChunk` + `NetworksView ovn-cluster` + `ImagesView` + `CreateWorkloadDrawer`)**:
   - `nginx/default.conf.template`에 `location = /ark.v1.ImageService/UploadImageChunk` (`client_max_body_size 5m`, `proxy_request_buffering off`) 추가.
   - `NetworksView.tsx` `"ovn-cluster"` 기본값 및 Target VPC 드롭다운 수정, `ImagesView`(4 MiB 청크 업로드·진행률·취소, URL 카탈로그 임포트, OCI 프리셋), `CreateWorkloadDrawer`(카탈로그 선택 + `CloudInitInput`) 구현.
6. **Live E2E Verification Gate (`VM 2072 ark-lab-01`, `https://192.168.200.72:30443`)**:
   - **고착 VM 회귀 복구 E2E**: 기존 깨진 `Subnet/test`(`spec.vpc: "vpc-prod"`)의 `Synced: false` / `PARENT_VPC_NOT_FOUND` 진단 및 연쇄 차단 확인 → `Subnet/test`를 `"ovn-cluster"`로 교체 복구 → **원래 고착된 동일 `VirtualMachine/prod-core/test`가 `Running`에 도달함**을 검증한다.
   - `kubectl auth can-i`로 4개 정적 승인 SA 및 관리 테넌트별 `default` SA 허용(`yes`), `ark-images`·미관리/시스템 NS 및 관리 해제 회수 완료 테넌트 SA 클론 거부(`no`) 확인, 신규 `ovn-cluster` 서브넷 + 불변 버전 `cloud-init` VM 실제 `Running` 부팅 및 Secret 회전/GC 확인, 청크 업로드·URL 임포트(리다이렉트/메타데이터 차단 포함)·OCI 등록 검증.

# Ark Cloud OS Phase 6 (`v0.4.0`) 아키텍처 및 계약 명세서: 내부 이미지 저장소(Glance) & Day-2 스토리지 관리 (Stage 1 · Stage 2 HCI)

- **문서 경로**: `docs/phase6-glance-day2-storage.md`
- **정형 검증 아티팩트**:
  - [ImageLifecycle.tla](../specs/tla/ImageLifecycle.tla) / [ImageLifecycle.cfg](../specs/tla/ImageLifecycle.cfg)
  - [StorageDay2.tla](../specs/tla/StorageDay2.tla) / [StorageDay2.cfg](../specs/tla/StorageDay2.cfg)
  - 샘플 `conform` 트레이스 6종: `../specs/tla/traces/{image_01..03,storage_01..03}.ndjson`
- **작성자**: Keel Architect (`ark` 구조·계약·경계 설계 & `everystate@0.4.6` TLA+ 모델 검증)
- **기준 베이스라인 (`v0.3.2` on `origin/main`)**:
  - `ark-os-image` (`Talos v1.9.5`, `Kubernetes v1.32.3`, `Flux v2.5.1`, `Kube-OVN v1.13.15`, `KubeVirt v1.4.0`, `CDI v1.61.0`)
  - `ark-control-plane` (`v0.3.2`, `GOMEMLIMIT=48MiB` / Pod limit `64Mi`, `ClusterSyncer`, `GitEngine` + `FluxNotifier`)
  - `ark-proto` (`v0.3.2`, `buf breaking` `FILE` 호환 필수)
  - `ark-web-console` (`v0.3.2`, nginx `:8443` reverse proxy + Zero-Green React/TS UI)
- **실클러스터 E2E 검증 타겟**: 격리 랩 VM `2072` (`ark-lab-01`, `https://192.168.200.72:30443`, `admin`/`admin`)

---

## 1. 핵심 요약 및 구조 설계 후보 비교 (`poteto-mode`)

**전용 `ark-images` 네임스페이스의 CDI(`DataVolume`·`DataSource`·`cdi-uploadproxy`) 스트리밍 카탈로그와 `state.git` 내부 2계층 스토리지 GitOps(`ark-storage-infra` `./storage/infra` → `ark-storage-clusters` `./storage/clusters`), 그리고 수동 시크릿 복사 없이 동작하는 비특권 읽기 전용 디스크 프로브(`ark-disk-probe`)를 결합해 OS 재설치나 Flux 소유권 충돌 없이 Glance형 내부 이미지 저장소와 Day-2 외부·HCI 스토리지 확장을 완결한다.**

### 1.1 핵심 경계별 아키텍처 후보 대조 및 채택 근거

#### 경계 A — 내부 이미지 저장소(`ark-images`) 상태 소유권 모델
- **후보 A1 (채택: `ark-images` K8s/CDI 네이티브 런타임 실행 + `ClusterSyncer` 무손실 카탈로그 복원 + 활동 감사 커밋)**:
  - 업로드·URL 임포트는 `ark-images` 네임스페이스에 CDI `DataVolume`(`cdi.kubevirt.io/storage.bind.immediate.requested: "true"`)과 `DataSource`를 즉시 생성하고, OCI `containerDisk` 항목은 `ConfigMap/img-oci-<id>`(`ark.cloud/catalog-image: "true"`)로 영속화한다.
  - 브라우저 직접 업로드는 `ark-control-plane`의 `64 KiB` 고정 버퍼 스트리밍 프록시(`/api/v1/images/{id}/upload`)가 `UploadTokenRequest` 단기 토큰을 발급받아 `cdi-uploadproxy` 내부 HTTPS(`/v1beta1/upload`)로 중계하며, 끊김·중단 시 미완성 `DataVolume`/`PVC`를 즉시 회수한다.
- **후보 A2 (기각: `state.git/images/`에 `DataVolume` YAML을 커밋하고 Flux가 생성하게 위임)**:
  - 브라우저 업로드 시 Flux 비동기 적용을 기다려야 해 `UploadReady` + `UploadTokenRequest` 동기 핸드셰이크가 불가능하며, 업로드 중단 시 컨트롤 플레인이 삭제한 미완성 `DataVolume`을 Flux가 다시 되살리는 레이스와 CDI 완료 후 `DataVolume` 상태 변경에 대한 Flux SSA 드리프트가 발생한다.

| 평가 항목 | 후보 A1 (K8s/CDI 런타임 + Informer 카탈로그) | 후보 A2 (`state.git` `DataVolume` GitOps) |
| :--- | :---: | :---: |
| 브라우저 대용량 파일 실시간 스트리밍 업로드 (`cdi-uploadproxy`) | ✓ | — |
| 업로드 끊김·포맷 오류 시 고아 `DataVolume`/스크래치 PVC 즉시 제거 | ✓ | — |
| `ark-control-plane` 재시작 시 카탈로그 100% 무손실 복원 (`ark-images` Watch) | ✓ | ✓ |
| Flux SSA와 CDI 컨트롤러 간 필드 소유권 충돌 없음 | ✓ | — |
| `GOMEMLIMIT=48MiB` 환경에서 수십 GiB 이미지 무버퍼 전송 | ✓ | — |

#### 경계 B — Stage 1 부트스트랩(`ark-stage-1-csi-git`) vs Day-2 스토리지 GitOps 소유권 분리
- **후보 B1 (채택: Stage 1 `IfNotPresent` 부트스트랩 시드 + 4개 대기 `HelmRelease` 전량 `state.git` 이관 + 2계층 `./storage/{infra,clusters}` 분리)**:
  - `ark-stage-1-csi-git`(`ark-bootstrap`, GitHub, `prune: true`, `24h`)에는 부트스트랩 필수 배관(5개 CSI `Namespace` `privileged` PSA, 4개 `HelmRepository`, `local-path-provisioner` Deployment/RBAC, `PVC/ark-state-git`)만 남기고, Stage 1 기동에 꼭 필요한 `StorageClass/local-path`와 `ConfigMap/local-path-config` 두 리소스에만 **`kustomize.toolkit.fluxcd.io/ssa: IfNotPresent`** + **`kustomize.toolkit.fluxcd.io/prune: disabled`**를 부여한다.
  - 4개 대기 `HelmRelease`(`csi-driver-nfs`, `democratic-csi`, `longhorn`, `rook-ceph`)는 `ark-stage-1-csi-git`에서 완전히 제거하여 `state.git`으로 단일 소유권을 이관한다 (`v0.3.2 -> v0.4.0` 업그레이드 시 `EnsureStorageInfraSeed`가 기존 라이브 오브젝트에 `prune: disabled`를 먼저 스탬핑해 무중단 인계).
  - `state.git` 내부 스토리지 경로를 두 개의 Flux `Kustomization`으로 분리한다:
    1. `Kustomization/ark-storage-infra` (`path: ./storage/infra`, `prune: true`, `wait: false`): 내장 K8s/Flux 스키마(`HelmRelease`, `StorageClass`, `local-path-config`, 디스크 클레임 `ConfigMap`) 전용.
    2. `Kustomization/ark-storage-clusters` (`path: ./storage/clusters`, `dependsOn: [ark-storage-infra]`, `prune: true`, `wait: false`, `retryInterval: 15s`): `HelmRelease`가 CRD를 설치한 뒤에야 검증 가능한 `CephCluster`, `CephBlockPool`, `CephFilesystem`, Longhorn 노드 디스크 CR 전용.
- **후보 B2 (기각: 단일 `Kustomization/ark-storage-infra` `./storage`에 `HelmRelease`와 `CephCluster` 동시 배치)**:
  - Rook-Ceph 활성화와 OSD 디스크 할당을 한 번에 커밋하면, `rook-ceph` Helm 차트가 설치되기 전에는 `cephclusters.ceph.rook.io` CRD가 클러스터에 존재하지 않아 `kustomize-controller` 전체 Dry-Run이 `no matches for kind "CephCluster"`로 실패하며 **`HelmRelease/rook-ceph` 활성화 자체를 영구 데드락**시킨다 (`StorageDay2.tla` 변이 검증 `SMUT4`로 입증).
- **후보 B3 (기각: Stage 1에 4개 `HelmRelease`를 그대로 두고 컨트롤 플레인이 K8s API로 직접 `suspend: false` 패치)**:
  - 24시간마다 `ark-stage-1-csi-git`이 `Override` SSA를 실행해 활성화된 CSI 어댑터를 다시 `suspend: true`로 꺼버리고 `local-path`를 강제로 기본 풀로 되돌려 이중 기본 풀(`Dual-Default StorageClass`) 장애를 일으킨다 (`StorageDay2.tla` 변이 검증 `SMUT1`로 입증).

| 평가 항목 | 후보 B1 (`IfNotPresent` 시드 + `./storage/{infra,clusters}`) | 후보 B2 (단일 `./storage` Kustomization) | 후보 B3 (K8s 직접 패치) |
| :--- | :---: | :---: | :---: |
| 신규 클러스터 Stage 1 콜드 부트 (`ark-state-git` 바인딩) 성공 | ✓ | ✓ | ✓ |
| 24시간 주기 `ark-stage-1-csi-git` 재조정 시 Day-2 설정 되돌림 방지 | ✓ | ✓ | — |
| Rook-Ceph / Longhorn 최초 활성화 시 미설치 CRD 데드락 원천 차단 | ✓ | — | ✓ |
| 모든 Day-2 스토리지 변경의 Git 감사 추적 및 선언적 복구 | ✓ | ✓ | — |

#### 경계 C — Talos `v1.9.5` 노드 물리 디스크 탐색(`ListNodeDisks`) 및 라이브 마운트
- **후보 C1 (채택: 비루트 `UID 65532` 읽기 전용 `ark-disk-probe` DaemonSet + 이중 모드 Talos 라이브 패치)**:
  - 동일 `ark-control-plane` 바이너리의 초경량 `--mode=disk-probe` DaemonSet(`runAsNonRoot: true`, `runAsUser: 65532`, `readOnlyRootFilesystem: true`, `capabilities.drop: ["ALL"]`, `hostPID: false`)이 호스트 `/sys/block`, `/run/udev/data`, `/dev/disk` 심볼릭 링크, `/var`(`HostToContainer` 읽기 전용 마운트의 `/proc/self/mountinfo`)만 읽어 `ConfigMap/ark-system/ark-node-disks-<node>`를 갱신한다. **수동 `talosconfig` 시크릿 복사가 전혀 없어도 설치 즉시 100% 동작**하며, `/dev/sdX` 블록 디바이스 노드를 컨테이너에 마운트하지 않아 물리 디스크 쓰기·파괴가 구조적으로 불가능하다.
  - 라이브 디스크 프로비저닝은 (1) Rook-Ceph의 경우 Talos 설정 변경 없이 100% 클러스터 내부에서 미포맷 raw 디스크를 OSD로 클레임하고, (2) Local/Longhorn의 경우 클러스터 내 Talos API 자격증명(`kubernetesTalosAPIAccess` 또는 `Secret/ark-system/ark-talos-config`)이 있으면 `ApplyConfiguration(NO_REBOOT)`으로 자동 포맷·마운트하며, 자격증명이 없는 기존 `v0.3.2` 노드에서는 `!system_disk` 가드가 박힌 무재부팅 `talosctl patch mc --mode=no-reboot` 패치 YAML을 안내하고 `ark-disk-probe`가 `/var/mnt/ark-<disk>` 마운트를 감지하는 즉시 나머지 클러스터 등록을 자동 완료한다.
- **후보 C2 (기각: `talosctl` gRPC `:50000` API 단독 탐색)**:
  - 기존 `v0.3.2` 클러스터(`ark-lab-01`)에는 클러스터 내부 Talos API 시크릿이 시드되어 있지 않아 관리자가 수동으로 시크릿을 넣기 전까지 디스크 목록 조회조차 실패한다.

| 평가 항목 | 후보 C1 (`ark-disk-probe` 읽기 전용 DS + 이중 모드 Talos 패치) | 후보 C2 (Talos gRPC API 단독 의존) |
| :--- | :---: | :---: |
| 수동 시크릿 복사 없이 기존 `v0.3.2` 클러스터 즉시 디스크 탐색 | ✓ | — |
| 최소 권한 (`UID 65532`, `drop: ALL`, 블록 디바이스 노드 미마운트) | ✓ | — |
| `v0.4.0` 신규 클러스터 무재부팅 전자동 Local/Longhorn 디스크 마운트 | ✓ | ✓ |
| 기존 `v0.3.2` 클러스터 안전한 가이드 패치 + 마운트 감지 자동 재개 | ✓ | — |

---

## 2. 라이브 VM `Provisioning` 고착 근본 원인 및 즉시 수정 계약 (Bonus Fix 포함)

### 2.1 `ark-lab-01` 라이브 버그 연쇄 메커니즘 (코드 실측 확인)

`v0.3.2` 코드베이스 대조 결과, 사용자가 `prod-core` 테넌트에서 만든 서브넷과 VM이 `RECONCILING` / `Provisioning`에 멈춘 정확한 원인은 아래 3단계 검증 구멍의 결합이다:

1. **프런트엔드 하드코딩 폴백 (`ark-web-console/src/views/NetworksView.tsx:102`)**:
   - `informer.go`는 Kube-OVN 기본 내장 `Vpc/ovn-cluster`를 `"system"` 테넌트로 분류한다.
   - 따라서 신규 테넌트(`prod-core`)에 커스텀 VPC가 아직 0개일 때 `vpcs` 배열이 비어 있고, `NetworksView.tsx:102`의 `vpc_id: selectedVpcId || vpcs[0]?.id || "vpc-prod"`가 클러스터에 존재하지 않는 **`"vpc-prod"`**를 주입했다.
2. **백엔드 Preflight 미존재 VPC·서브넷 통과 버그 (`ark-control-plane/pkg/validator/validator.go:527,765,368-376`)**:
   - `preflightSubnet`(`validator.go:527`)은 `validateNetworkRefOwner`만 호출했는데, `validateNetworkRefOwner`(`validator.go:781`)는 `v.store.GetVpc("", trimmed)`가 **`ok == false`(미존재 VPC!)일 때 `"", false`(충돌 없음)를 반환**했다. 즉 다른 테넌트 소유 VPC만 막고 **아예 존재하지 않는 VPC(`"vpc-prod"`)는 통과**시켰다!
   - 동시에 `preflightWorkload`(`validator.go:368-376`)에서도 사용자가 `Static IP`를 비워 두면(`ipStr == ""`, IPAM 자동 할당) `validateIPInSubnetWithOverlay` 호출이 건너뛰어져 **존재하지 않는 `subnet_id` 참조가 Preflight를 통과**했다.
3. **순정 Kube-OVN `v1.13.15` 웹훅 부재로 DryRun 통과 후 컨트롤러 고착**:
   - 순정 Kube-OVN `v1.13.15`는 `subnets.kubeovn.io`에 대한 `ValidatingAdmissionWebhook`을 기본 활성하지 않으므로 `spec.vpc: "vpc-prod"`가 SSA `DryRunAll`과 Flux 적용을 그대로 통과했고, 이후 `kube-ovn-controller`가 미존재 논리 라우터 `"vpc-prod"` 때문에 서브넷 초기화를 멈추면서 `virt-launcher` Pod CNI 플럼빙과 `BatchWatchdog`이 영구 대기 상태에 빠졌다.

### 2.2 정확한 수정 규격 (`ark-web-console` + `ark-control-plane`)

1. **`ark-web-console/src/views/NetworksView.tsx`**:
   - `"vpc-prod"` 문자열을 전면 제거하고 기본 폴백을 Kube-OVN 실제 내장 클러스터 VPC인 **`"ovn-cluster"`**(`selectedVpcId || vpcs[0]?.id || "ovn-cluster"`)로 교체한다.
   - `New Subnet` 드로어에 명시적 **Target VPC `<select>` 드롭다운**을 추가하여, 테넌트 전용 VPC 목록과 함께 항상 `"ovn-cluster (Shared Default Cluster VPC)"`를 선택할 수 있게 노출한다.
2. **`ark-control-plane/pkg/validator/validator.go` & `pkg/server/handlers.go`**:
   - `Validator`에 존재성 검증 헬퍼 2종을 추가한다:
     ```go
     func (v *Validator) vpcExistsForTenant(tenant, vpcID string, ov *stagedOverlay) (exists bool, conflictOwner string)
     func (v *Validator) subnetExistsForTenant(tenant, subnetID string, ov *stagedOverlay) (exists bool, conflictOwner string)
     ```
   - **`vpcExistsForTenant` 규칙**:
     1. `adapters.IsSharedVpcName(vpcID)`(`"ovn-cluster"`)이면 `(true, "")`.
     2. `ov != nil`이고 `ov.clusterVpcs[vpcID]`에 스테이징되어 있으면 테넌트 일치 시 `(true, "")`, 불일치 시 `(false, staged.tenant)`.
     3. `ov != nil && ov.deletedClusterVpcs[vpcID]`이면 `(false, "")`.
     4. `v.store.GetVpc("", vpcID)`가 존재하면 테넌트 일치 시 `(true, "")`, 불일치 시 `(false, existing.TenantId)`.
     5. 그 외 모든 경우 **`(false, "")` → `failResult(op.OperationId, "preflight", "spec.vpc_id", "VPC_NOT_FOUND", fmt.Sprintf("vpc %s does not exist (create it first or use ovn-cluster)", vpcID))` 즉시 거부**!
   - 적용 지점:
     - `preflightSubnet`: `vpcID`가 비어 있으면 `"ovn-cluster"`로 정규화하고, 비어 있지 않으면 `vpcExistsForTenant`로 미존재 VPC(`VPC_NOT_FOUND`)와 타 테넌트 VPC(`OWNER_CONFLICT`)를 모두 차단.
     - `preflightWorkload` & `preflightFloatingIP`: `spec["vpc_id"]`가 비어 있지 않을 때 `vpcExistsForTenant` 검증, 그리고 모든 NIC의 `subnet_id`(비어 있지 않을 때, **`ip_address == ""`인 자동 IPAM 케이스 포함!**)에 대해 `subnetExistsForTenant`로 미존재 서브넷(`SUBNET_NOT_FOUND`)을 즉시 차단.
     - `CreateSubnet` 직접 RPC 핸들러(`pkg/server/handlers.go`)도 동일하게 `Validator` 경로를 거치도록 강제한다.

---

## 3. `ark-proto` `v0.4.0` 무중단 가산 계약 (`100% buf lint & buf breaking 호환`)

> [!IMPORTANT]
> `ark-proto/buf.yaml`은 `lint: STANDARD` 및 `breaking: FILE`을 강제한다. 기존 8개 `.proto` 파일의 어떤 메시지·필드 번호·타입·enum·서비스 시그니처도 수정하거나 삭제하지 않으며, 오직 가산(additive) 필드·enum 값과 신규 파일 `image.proto`, `storage_admin.proto`만 추가한다.

### 3.1 기존 `.proto` 파일 가산 변경 3곳

#### (1) `proto/ark/v1/common.proto` — `ActionType` 감사 이벤트 enum 확장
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

#### (2) `proto/ark/v1/workload.proto` — 카탈로그 부팅 및 `CloudInitConfig` 가산
```protobuf
message CloudInitConfig {
  string username = 1;
  // 입력 전용: 서버가 즉시 SHA-512 crypt($6$)로 해시해 K8s Secret에만 저장하며,
  // Git YAML이나 조회 응답(GetWorkload/ListWorkloads/WatchWorkloads)에는 절대 반환하지 않는다(항상 빈 문자열).
  string password = 2;
  repeated string ssh_authorized_keys = 3;
  string secret_name = 4; // 읽기 전용 상태 표시용 (예: "web-vm-01-cloudinit")
}

message WorkloadSpec {
  uint32 vcpu = 1;
  uint64 memory_mib = 2;
  string image_ref = 3;
  string gpu_profile = 4;
  repeated NetworkAttachment nics = 5;
  repeated VolumeAttachment volumes = 6;
  map<string, string> labels = 7;
  // Phase 6 (v0.4.0) additive fields:
  string image_id = 8;
  uint64 boot_disk_gib = 9;
  string boot_storage_pool = 10;
  CloudInitConfig cloud_init = 11;
}
```

#### (3) `proto/ark/v1/storage.proto` — `StoragePool` Day-2 메타데이터 가산
```protobuf
message StoragePool {
  string name = 1;
  string csi_driver = 2;
  uint64 total_bytes = 3;
  uint64 used_bytes = 4;
  bool supports_rwx = 5;
  bool default_pool = 6;
  // Phase 6 (v0.4.0) additive fields:
  string backend_id = 7;
  uint32 bound_pvc_count = 8;
  string reclaim_policy = 9;
  string volume_binding_mode = 10;
  map<string, string> parameters = 11;
}
```

### 3.2 신규 `proto/ark/v1/image.proto` (`ImageService`)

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
  string upload_path = 2; // "/api/v1/images/<id>/upload"
  string upload_session_token = 3; // 단일 사용 X-Ark-Upload-Session 헤더 값
  uint64 max_upload_bytes = 4;
  google.protobuf.Timestamp expires_at = 5;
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
  rpc RegisterOciImage(RegisterOciImageRequest) returns (RegisterOciImageResponse);
  rpc DeleteImage(DeleteImageRequest) returns (DeleteImageResponse);
  rpc WatchImages(WatchImagesRequest) returns (stream WatchImagesResponse);
}
```

### 3.3 신규 `proto/ark/v1/storage_admin.proto` (`StorageAdminService` — Stage 1 & Stage 2 통합)

```protobuf
syntax = "proto3";

package ark.v1;

import "ark/v1/common.proto";
import "ark/v1/storage.proto";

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
  string node = 1; // "DEFAULT_PATH_FOR_NON_LISTED_NODES" 또는 실제 노드명
  repeated string paths = 2;
}

message StorageBackend {
  string id = 1; // "local-path" | "csi-driver-nfs" | "democratic-csi" | "longhorn" | "rook-ceph"
  string display_name = 2;
  StorageBackendKind kind = 3;
  string csi_driver = 4;
  string namespace = 5;
  bool enabled = 6;
  bool system_protected = 7; // local-path == true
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
  string driver_type = 1; // "zfs-generic-iscsi" | "freenas-api-iscsi" | "generic-iscsi"
  string portal = 2;
  string iqn = 3;
  string fs_type = 4; // "ext4" | "xfs"
  string chap_username = 5;
  string chap_password = 6; // 입력 전용: K8s Secret에만 저장, Git 미기록
  string driver_config_yaml = 7; // 입력 전용 고급 설정: K8s Secret에만 저장, Git 미기록
}

message LocalPathPoolConfig {
  repeated LocalPathNodeEntry node_path_map = 1;
}

message LonghornPoolConfig {
  uint32 number_of_replicas = 1; // 0이면 클러스터 토폴로지 자동(단일 노드=1, 3+노드=3)
  bool migratable = 2;
  string disk_selector = 3;
}

message RookCephPoolConfig {
  uint32 replica_size = 1; // 0이면 클러스터 토폴로지 자동(단일 노드=1, 3+노드=3)
  bool enable_cephfs_rwx = 2;
}

message NodeDisk {
  string node_name = 1;
  string dev_path = 2; // "/dev/sdb"
  string stable_id = 3; // "/dev/disk/by-id/..." (없으면 WWN/serial 합성)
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
  string claimed_by = 14; // "" | "os" | "local-path" | "longhorn" | "rook-ceph" | "external"
  DiskClaimPhase claim_phase = 15;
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
  string reclaim_policy = 3; // "Delete" (기본) | "Retain"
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
  bool force = 2;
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
  string node_name = 1; // 비어 있으면 전체 노드 반환
}

message ListNodeDisksResponse {
  repeated NodeDisk disks = 1;
  bool talos_in_cluster_api_available = 2;
  bool single_node_cluster = 3;
}

message ProvisionNodeDiskRequest {
  string node_name = 1;
  string dev_path = 2; // "/dev/sdb"
  string stable_id = 3; // 선택적 일치 확인용 WWN/by-id
  HciProvisionTarget target = 4;
  string pool_name = 5; // 비어 있으면 기본 풀명 자동("longhorn-rwx" / "ceph-rbd" / "local-path")
  bool set_default = 6;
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
  rpc ProvisionNodeDisk(ProvisionNodeDiskRequest) returns (ProvisionNodeDiskResponse);
}
```

---

## 4. Pillar 1 상세 설계 — 내부 이미지 저장소 (OpenStack Glance 스타일) & VM `cloud-init`

```mermaid
sequenceDiagram
    participant UI as ark-web-console
    participant NGX as nginx (:30443/:8443)<br/>proxy_request_buffering off
    participant CP as ark-control-plane<br/>(64 KiB Streaming Proxy)
    participant K8S as K8s API (ark-images)
    participant UP as cdi-uploadproxy (:443)
    participant CDI as cdi-uploadserver / importer

    UI->>CP: 1. ImageService.InitImageUpload(name, format, size, pool)
    CP->>K8S: Create DataVolume (source.upload, bind.immediate=true) + DataSource
    CP-->>UI: upload_path + single-use upload_session_token
    UI->>NGX: 2. POST /api/v1/images/{id}/upload (Bearer JWT + Session Token)
    NGX->>CP: Unbuffered HTTP/1.1 chunked stream
    CP->>CP: Consume session token + Acquire uploadSem (max 2)<br/>Peek 36 KiB: magic-byte & QCOW2 virtual_size check
    CP->>K8S: Wait UploadReady -> Create UploadTokenRequest
    K8S-->>CP: Short-lived CDI JWT (status.token)
    CP->>UP: POST /v1beta1/upload (TLS, 64 KiB io.CopyBuffer)
    UP->>CDI: Stream & convert to raw Golden PVC
    CP-->>UI: WatchImages stream (progress_pct 0..100% -> READY)
```

### 4.1 `ark-images` 전용 네임스페이스, `WaitForFirstConsumer` 데드락 방지, 교차 네임스페이스 클론 RBAC

1. **`WaitForFirstConsumer` 즉시 바인딩 필수 어노테이션**:
   - `ark-os-image/bootstrap/stage-2-kubevirt/cdi.yaml`은 `HonorWaitForFirstConsumer`를 활성화하고 있으며 기본 `StorageClass/local-path`는 `volumeBindingMode: WaitForFirstConsumer`다.
   - 소비자 VM 파드가 없는 골든 이미지 `DataVolume`을 그냥 만들면 `PendingFirstConsumer` 상태에서 영구 대기해 `cdi-uploadserver`와 `cdi-importer` 파드가 절대 뜨지 않는다.
   - 따라서 `ark-images`에 생성하는 **모든 골든 이미지 `DataVolume`은 반드시 `metadata.annotations["cdi.kubevirt.io/storage.bind.immediate.requested"] = "true"`를 부착**한다.
2. **교차 네임스페이스 CDI 클론 인가 (`datavolumes/source`)**:
   - 테넌트 네임스페이스(`prod-core` 등)의 `VirtualMachine.spec.dataVolumeTemplates`가 `ark-images`의 `DataSource`를 클론할 때, CDI 웹훅은 요청 주체(`ServerSideDryRunner` Impersonation 사용자, Flux `kustomize-controller`, KubeVirt `virt-controller`)에 대해 `ark-images` 네임스페이스의 `cdi.kubevirt.io` `datavolumes/source` `create` 권한을 검사한다.
   - `ark-os-image/bootstrap/stage-2-kubevirt/ark-images.yaml`(신규 파일)에 아래 매니페스트를 기본 배포한다:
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
       - kind: Group
         name: system:authenticated
         apiGroup: rbac.authorization.k8s.io
       - kind: Group
         name: system:serviceaccounts
         apiGroup: rbac.authorization.k8s.io
     ```

### 4.2 3대 이미지 인제스트 경로 상세 계약

#### 경로 (a) 브라우저 직접 파일 업로드 (`.qcow2`, `.img`, `.raw`, `.iso`)
- **Nginx 무버퍼 대용량 스트리밍 설정 (`ark-web-console/nginx/default.conf.template`)**:
  - `ark-web-console` 컨테이너는 `memory: 32Mi` 및 `emptyDir` `/var/cache/nginx` 위에서 동작하므로, 기존 `location ^~ /api/v1/` 앞에 업로드 전용 무버퍼 블록을 배치한다:
    ```nginx
    location ~ ^/api/v1/images/[^/]+/upload$ {
        client_max_body_size 0;
        proxy_request_buffering off;
        proxy_buffering off;
        proxy_http_version 1.1;
        proxy_ssl_verify off;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_pass ${ARK_CONTROL_PLANE_UPSTREAM};
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Connection "";
    }
    ```
- **컨트롤 플레인 스트리밍 프록시 (`pkg/images/upload.go`, `GOMEMLIMIT=48MiB` 보호)**:
  1. **용량 산식 및 동시성 제한**:
     - `--max-image-upload-bytes` (기본 `32 GiB`), 동시 업로드 세마포어 `maxUploadSlots = 2`.
     - 할당 PVC 크기: `pvcGiB = max(req.VirtualDiskGib, ceil(float64(req.ExpectedSizeBytes)*1.15 / GiB), 1)`.
  2. **단일 사용 세션 토큰 & 36 KiB 매직 헤더 선검증**:
     - `POST /api/v1/images/{id}/upload`는 Bearer JWT 인증 + `X-Ark-Upload-Session` 헤더를 원자적으로 `CompareAndSwap` 소비하여 동일 이미지에 대한 중복 스트림을 원천 차단한다 (`ImageLifecycle.tla` `SingleUseUploadSession`).
     - `http.MaxBytesReader(w, r.Body, session.MaxBytes)`로 상한을 강제하고, 최초 최대 `36,864` 바이트(`36 KiB`)만 읽어 포맷을 판별한다:
       - `QCOW2`: 오프셋 `0..3 == "QFI\xfb"` 및 버전 `2|3`(`4..7`) 확인 + 오프셋 `24..31`의 Big-Endian `uint64` 가상 디스크 크기가 할당된 `pvcGiB`를 초과하면 수십 GiB 전송 전에 **즉시 `422 VIRTUAL_SIZE_EXCEEDS_DISK`로 거절 및 정리**!
       - `ISO`: 오프셋 `0x8001`(`32769`) `"CD001"` 또는 UDF `"BEA01"` 확인.
       - `RAW` / `IMG`: HTML/XML/JSON 에러 텍스트 및 ELF 실행 바이너리(`0x7f 'E' 'L' 'F'`)를 거부하고 디스크 이미지/압축 스트림(`.gz` `1f 8b`, `.xz` `fd 37 7a 58 5a 00`) 허용.
  3. **CDI `UploadTokenRequest` 및 `64 KiB` 고정 청크 중계**:
     - `DataVolume/<id>`의 `UploadReady`(`cdi.kubevirt.io/storage.pod.ready == "true"`)를 최대 `45s` Watch한 뒤 `upload.cdi.kubevirt.io/v1beta1` `UploadTokenRequest`를 생성해 `status.token`을 획득한다.
     - `https://cdi-uploadproxy.cdi.svc.cluster.local:443/v1beta1/upload`로 내부 TLS 스트림(`Secret/cdi/cdi-uploadproxy-signer-bundle` 또는 클러스터 CDI CA 검증, `Authorization: Bearer <token>`)을 열고 고정 `64 KiB` 슬라이스 하나만 재사용하는 `io.CopyBuffer`로 중계한다 (업로드당 힙 사용량 `< 128 KiB`).
     - 바이트 카운터가 `1%` 또는 `500ms` 간격으로 `Store`의 `progress_pct`를 갱신해 `WatchImages` 구독자에게 실시간 푸시한다.
  4. **연결 끊김 · 타임아웃 · 실패 시 무고아(Zero-Orphan) 정리**:
     - 브라우저 연결 해제(`r.Context().Done()`), 크기 초과, 매직 헤더 불일치, `cdi-uploadproxy` 오류, 또는 `InitImageUpload` 후 `15m` 내 미전송 타임아웃 발생 시 즉시 업스트림 스트림을 취소하고 미완성 `DataVolume/<id>` 및 `PVC/<id>`를 삭제해 디스크 누수를 `0`으로 유지한다 (`NoOrphanUploadOrFailedVolumes`).

#### 경로 (b) HTTP/HTTPS URL 임포트 (`CreateImageFromUrl`) 및 홈랩 SSRF 방어 정책
- CDI `cdi-importer` 파드는 클러스터 내부 네트워크에서 URL을 직접 다운로드하므로 **엄격한 3계층 SSRF 검증기(`pkg/images/ssrf.go`)**를 거친다 (호스트명 DNS 해석 결과의 **모든 IPv4/IPv6 주소**에 대해 검사):

| 등급 | 대상 IP / 도메인 / 포트 범위 | 정책 (`v0.4.0`) |
| :--- | :--- | :--- |
| **Tier 0 — 무조건 영구 차단** | • 클라우드 메타데이터·링크로컬: `169.254.0.0/16` (`169.254.169.254` 포함!), `fe80::/10`<br>• 루프백·미지정: `127.0.0.0/8`, `::1/128`, `0.0.0.0/8`<br>• K8s 내부 대역: Pod `10.244.0.0/16`, Service `10.96.0.0/12`, Kube-OVN Join `100.64.0.0/16`<br>• 클러스터 내부 도메인: `*.cluster.local`, `*.svc`, `localhost`<br>• 클러스터 소속 모든 `Node.InternalIP` (예: `192.168.200.72`의 `:6443`, `:50000`, `:10250`, `:30443`) | **어떤 플래그로도 허용 불가 (`SSRF_BLOCKED_TARGET`)** (`ImageLifecycle.tla` `SSRFMetadataNeverImported`) |
| **Tier 1 — 홈랩 사설 LAN (RFC1918 / ULA)** | `192.168.0.0/16`, `172.16.0.0/12`, `10.0.0.0/8` (단 Tier 0 대역과 클러스터 노드 자체 IP 제외), 포트 `80/443/8000/8080/8443` | `--image-import-allow-private-lan=true`(홈랩 설치 프로필 기본 활성화, 또는 `--image-import-allowed-cidrs` 명시 CIDR)일 때만 허용 (사내 Proxmox/NAS 로컬 미러 지원) |
| **Tier 2 — 공인 글로벌 유니캐스트** | 공식 클라우드 이미지 서버 (`cloud-images.ubuntu.com`, `cloud.debian.org`, `download.fedoraproject.org` 등) | `https://` 기본 허용 (`http://`는 `--image-import-allow-http=true`일 때만 허용) |

#### 경로 (c) OCI `containerDisk` 카탈로그 등록 (`RegisterOciImage`)
- `ark-images` 네임스페이스에 `ConfigMap/img-oci-<id>`(`labels: {"ark.cloud/catalog-image": "true"}`)를 생성하며 생성 즉시 `IMAGE_STATUS_READY`(`progress_pct = 100`)가 된다.
- UI 드로어에서 1클릭 등록 가능한 공식 프리셋 4종:
  - `quay.io/kubevirt/cirros-container-disk-demo:latest` (`CirrOS 0.6`, `min_disk_gib: 1`)
  - `quay.io/containerdisks/ubuntu:24.04` (`Ubuntu 24.04 LTS`, `min_disk_gib: 10`)
  - `quay.io/containerdisks/debian:12` (`Debian 12 Bookworm`, `min_disk_gib: 10`)
  - `quay.io/containerdisks/fedora:44` (`Fedora Cloud`, `min_disk_gib: 10`)

### 4.3 VM 부팅 통합 (`dataVolumeTemplates`) 및 무평문 `cloudInitNoCloud` Secret 계약

1. **`BuildVirtualMachineYAML`(`pkg/adapters/manifests.go`) 3가지 이미지 부팅 분기**:
   - **분기 1 (`spec.image_id` -> `Upload`/`URL` 골든 이미지)**:
     - `Validator.preflightWorkload`가 `image.Status == IMAGE_STATUS_READY`임을 강제하며(`UPLOADING`/`IMPORTING`/`FAILED` 시 `IMAGE_NOT_READY` 거부), `bootDiskGiB = max(spec.boot_disk_gib, image.MinDiskGib, image.VirtualDiskGib, 10)`, `bootPool = spec.boot_storage_pool` (비어 있으면 현재 기본 `StoragePool`)을 결정한다.
     - 일반 디스크 이미지(`QCOW2`/`RAW`/`IMG`)인 경우 `VirtualMachine.spec.dataVolumeTemplates`에 `sourceRef: {kind: "DataSource", name: image.Name, namespace: "ark-images"}`를 방출하고 `bootdisk`(`bootOrder: 1`, `bus: virtio`)로 마운트한다.
     - 설치용 `ISO` 이미지인 경우 `cdrom` 볼륨(`cdrom: {bus: "sata"}`, `bootOrder: 1`)으로 클론된 ISO를 물리고 빈 루트 `DataVolume`(`source.blank: {}`, `<vm>-root`, `bootOrder: 2`, `bus: virtio`)을 함께 생성해 VNC 콘솔에서 OS 설치가 가능하게 한다.
   - **분기 2 (`spec.image_id` -> `OCI` 카탈로그 또는 일반 OCI `spec.image_ref`)**:
     - 기존과 100% 호환되는 `containerDisk: {image: resolvedOciRef}`를 방출한다.
   - **분기 3 (`spec.image_ref`에 `https://` 또는 허용된 `http://` 직접 URL 입력)**:
     - 동일한 `ssrf.ValidateImportURL` 검증 후 `VirtualMachine.spec.dataVolumeTemplates`에 `source.http.url`을 직접 방출한다.
2. **무평문 `cloudInitNoCloud` Kubernetes Secret 격리 계약 (`NoPlaintextCloudInitInGit`)**:
   - **절대 금지**: `state.git`의 `manifest.yaml`, Git 커밋 메시지/트레일러, `ActivityEvent`, `GhostBlueprintPreview` 어디에도 비밀번호 평문이나 해시를 기록하지 않는다.
   - **실행 순서**:
     1. `ValidateTransaction` / `DryRun`: `cloud_init`이 지정되면 메모리에서 `#cloud-config`를 조합해 `Secret/<tenant>/<vm>-cloudinit`에 대해 **`DryRun: []string{metav1.DryRunAll}`** 검증만 수행한다.
     2. `CommitTransaction` / `CreateWorkload`:
        - 사용자가 입력한 `password`를 Go 서버 메모리에서 즉시 랜덤 16바이트 솔트 기반 **SHA-512 crypt(`$6$<salt>$<hash>`)**로 단방향 해시하여 `#cloud-config`를 생성한다(클러스터 `Secret` 내부와 게스트 `/var/lib/cloud`에조차 평문 비밀번호가 남지 않는다!):
          ```yaml
          #cloud-config
          users:
            - default
            - name: ubuntu
              sudo: ALL=(ALL) NOPASSWD:ALL
              shell: /bin/bash
              lock_passwd: false
              passwd: "$6$rounds=656000$<salt>$<sha512crypt>"
              ssh_authorized_keys:
                - ssh-ed25519 AAAAC3Nza...
          ssh_pwauth: true
          ```
        - K8s API에 `Secret/<tenant>/<vm>-cloudinit` (`type: Opaque`, **`data.userdata`** 소문자 키 고정, `annotations: {"kustomize.toolkit.fluxcd.io/prune": "disabled"}`)을 Upsert한다 (신규 테넌트면 `Namespace/<tenant>` 선행 보장; 커밋 실패 시 보상 삭제).
        - `state.git`에 기록되는 `VirtualMachine` YAML에는 오직 `secretRef`만 포함한다:
          ```yaml
          volumes:
            - name: bootdisk
              dataVolume:
                name: web-vm-01-boot
            - name: cloudinitdisk
              cloudInitNoCloud:
                secretRef:
                  name: web-vm-01-cloudinit
          ```
        - `DeleteWorkload` 및 `BatchWatchdog` 생성 롤백 시 `<vm>-cloudinit` Secret도 함께 정리한다.

---

## 5. Pillar 2 상세 설계 — Day-2 스토리지 백엔드 & 풀 관리 (Stage 1)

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
        INFRA["Kustomization/ark-storage-infra<br/>(path: ./storage/infra, prune: true, wait: false)<br/>- 4 CSI HelmReleases (suspend true/false)<br/>- ConfigMap/local-path-config (Override)<br/>- All StorageClasses (is-default-class atomic)<br/>- Disk Claim ConfigMaps"]
        CLUSTERS["Kustomization/ark-storage-clusters<br/>(path: ./storage/clusters, dependsOn: ark-storage-infra,<br/>prune: true, wait: false, retryInterval: 15s)<br/>- CephCluster + CephBlockPool + CephFilesystem<br/>- Longhorn Node Disk Specs"]
        INFRA --> CLUSTERS
    end

    LP_SEED -.->|"Stage 1 최초 생성만 수행<br/>이후 존재 시 100% 스킵"| INFRA
```

1. **Talos `v1.9.5` CSI 네임스페이스 `privileged` PSA 레이블 필수 보강 (`ark-os-image`)**:
   - 현재 `v0.3.2`의 `bootstrap/stage-1-csi-git/adapters/{csi-driver-nfs,democratic-csi,longhorn,rook-ceph}/*.yaml`에는 `pod-security.kubernetes.io/enforce: privileged`가 빠져 있어, 어댑터를 켜는 순간 Talos 기본 `baseline` PSA가 모든 CSI 노드 DaemonSet(`privileged: true`, 호스트 마운트 전파)을 거부한다.
   - 4개 CSI `Namespace` 모두에 `pod-security.kubernetes.io/{enforce,audit,warn}: privileged`와 `kustomize.toolkit.fluxcd.io/prune: disabled`를 추가한다.
2. **`state.git` 디렉터리 레이아웃 (`./storage/`)**:
   ```text
   storage/
     infra/
       backends/
         local-path-config.yaml     # ConfigMap/local-path-storage/local-path-config (prune: disabled)
         csi-driver-nfs.yaml        # HelmRelease/csi-nfs/csi-driver-nfs (prune: disabled)
         democratic-csi.yaml        # HelmRelease/democratic-csi/democratic-csi (prune: disabled)
         longhorn.yaml              # HelmRelease/longhorn-system/longhorn (prune: disabled)
         rook-ceph.yaml             # HelmRelease/rook-ceph/rook-ceph (prune: disabled)
       pools/
         local-path.yaml            # StorageClass/local-path (prune: disabled)
         <pool-name>.yaml           # Day-2 StorageClass (삭제 시 ark-storage-infra가 자동 prune!)
       claims/
         <node>--<disk-id>.yaml     # HCI 물리 디스크 상호배제 클레임 ConfigMap
     clusters/
       .gitkeep
       rook-ceph-cluster.yaml       # CephCluster/rook-ceph/rook-ceph (Rook 활성화 시 생성)
       rook-ceph-pool-<name>.yaml   # CephBlockPool / CephFilesystem
   ```
3. **`EnsureStorageInfraSeed` 무중단 부트스트랩/마이그레이션 (`ark-control-plane` 기동 시 1회 멱등 실행)**:
   - `state.git`에 `storage/infra/pools/local-path.yaml`이 아직 없으면 현재 클러스터의 라이브 `StorageClass/local-path`, `ConfigMap/local-path-config`, 4개 `HelmRelease` 상태를 읽어(없으면 기본값 `suspend: true`, `local-path` `is-default-class: "true"`) 라이브 오브젝트에 `kustomize.toolkit.fluxcd.io/prune: disabled`를 먼저 패치한 뒤 `./storage/infra/**` 초기 커밋을 생성한다.
4. **`FluxNotifier` 및 `Receiver/ark-tenant-webhook` 동기화**:
   - `ark-os-image/bootstrap/stage-3-ark-core/receiver.yaml`에 `Kustomization/ark-storage-infra`와 `Kustomization/ark-storage-clusters`를 추가하고, `Receiver/ark-tenant-webhook` 타겟을 `[GitRepository/ark-state-git, Kustomization/ark-tenants, Kustomization/ark-storage-infra, Kustomization/ark-storage-clusters]` 4개로 확장한다 (`ark-static-infra`는 여전히 철저히 제외!).
   - `FluxNotifier.Notify`는 커밋된 `paths`에 `storage/`가 포함되면 `GitRepository/ark-state-git` → `Kustomization/ark-storage-infra`(및 `storage/clusters/` 포함 시 `Kustomization/ark-storage-clusters`)에 `reconcile.fluxcd.io/requestedAt` 어노테이션을 즉시 패치한다.

### 5.2 백엔드·풀 생성/편집/원자적 기본 풀 전환 및 안전 가드

1. **대기 CSI 원클릭 활성화/일시중지 (`SetStorageBackendEnabled`)**:
   - `storage/infra/backends/<id>.yaml`의 `spec.suspend`를 `false`/`true`로 전환 커밋한다.
   - `ClusterSyncer`가 `HelmRelease`(`helm.toolkit.fluxcd.io/v2`), `CSIDriver`(`storage.k8s.io/v1`), 백엔드 네임스페이스 파드 Ready 수를 실시간 감시해 `STANDBY` → `ACTIVATING` → `READY` (오류 시 `DEGRADED`)를 `WatchStorageBackends`로 스트리밍한다.
2. **외부 스토리지 풀**:
   - **NFS (`csi-driver-nfs`)**: `csi-driver-nfs`가 `STANDBY`이면 같은 Git 커밋에서 자동으로 `suspend: false`로 깨우고, `server`(Tier 0 SSRF/루프백/메타데이터 차단), `share`(`/`로 시작, `..` 금지), `mount_options`(화이트리스트: `nfsvers=4.1`, `nfsvers=4.2`, `nfsvers=3`, `hard`, `soft`, `noatime`, `nodiratime`, `tcp`, `nolock`, `rsize=<int>`, `wsize=<int>`, `timeo=<int>`, `retrans=<int>`)를 검증한 뒤 `provisioner: nfs.csi.k8s.io` `StorageClass`를 커밋한다.
   - **iSCSI / SAN (`democratic-csi`)**: CHAP 비밀번호·TrueNAS API 키·SSH 개인키가 포함된 `driver-config-file.yaml`은 **절대 `state.git`에 커밋하지 않고** `Secret/democratic-csi/<pool>-driver-config`(`kustomize.toolkit.fluxcd.io/prune: disabled`)에 직접 기록하며, `HelmRelease/democratic-csi`에는 `driver.existingConfigSecret` 참조와 `StorageClass`(`provisioner: org.democratic-csi.iscsi`)만 Git에 커밋한다.
3. **`local-path` 노드 경로 편집 (`UpdateStoragePool` / `CreateStoragePool`)**:
   - 허용 경로 접두사: `/var/lib/...` 또는 `/var/mnt/...` 하위의 정규화된 절대 경로만 허용하며, Talos/K8s 핵심 시스템 경로(`/var/lib/etcd`, `/var/lib/kubelet`, `/var/lib/containerd`, `/var/lib/cni`, `/var/lib/openvswitch`, `/var/lib/ovs-config`, `/var/lib/rook`)와의 상위·하위 중첩을 거부한다.
   - `storage/infra/backends/local-path-config.yaml`을 갱신하면 `local-path-provisioner`가 볼륨 마운트 변경을 자동 감지해 무재시작 반영한다.
4. **원자적 `DEFAULT` StorageClass 전환 (`SetDefaultStoragePool`)**:
   - 전환 대상 풀의 백엔드가 `STORAGE_BACKEND_STATUS_READY`인지 확인한 뒤, **`gitengine.Lease` 아래 단일 커밋**에서 `./storage/infra/pools/*.yaml` 전체를 순회해 대상 풀에만 `storageclass.kubernetes.io/is-default-class: "true"`, 기존 기본 풀을 포함한 나머지 모든 풀에 명시적으로 `"false"`를 기록한다 (`ExactlyOneDefaultPool`).
   - 기존 `PVC/ark-system/ark-state-git`(`10Gi`)과 `PVC/ark-system/ark-tls-ca`(`1Gi`)는 이미 `local-path` PV에 바인딩되어 있고 `local-path-provisioner`는 상시 활성(`system_protected: true`)이므로 100% 무영향 보존된다 (`SystemPVCsAlwaysPreserved`).
5. **삭제·일시중지 보호 가드 (`ActivePVCsBlockDeleteAndSuspend`)**:
   - `local-path` 백엔드 비활성화 및 `local-path` 풀 삭제는 무조건 거부(`PROTECTED_SYSTEM_BACKEND` / `PROTECTED_SYSTEM_POOL`).
   - 현재 `default_pool == true`인 풀 삭제 거부(`CANNOT_DELETE_DEFAULT_POOL` — 다른 풀로 기본 풀 전환 후 삭제).
   - 전체 네임스페이스(`ark-system`, `ark-images`, 모든 테넌트)의 PVC 중 `spec.storageClassName == poolName`인 PVC가 1개라도 있으면 `force=false`일 때 `POOL_HAS_ACTIVE_PVCS`로 삭제를 거부하며(`ark-system` PVC가 물린 경우 `force=true`여도 거부), 백엔드 일시중지 역시 소속 풀이나 바인딩된 PVC, 클레임된 HCI 디스크가 남아 있으면 거부한다.

---

## 6. Pillar 3 상세 설계 — Day-2 HCI 빈 디스크 확장 (Stage 2: Longhorn & Rook-Ceph)

### 6.1 무설정(Zero-Secret) 비특권 디스크 탐색기 (`ark-disk-probe` DaemonSet)

`ark-os-image/bootstrap/stage-3-ark-core/ark-core.yaml`에 동일 컨트롤 플레인 이미지를 재사용하는 초경량 읽기 전용 DaemonSet을 추가한다:

- **보안 컨텍스트 (최소 권한)**:
  - `runAsNonRoot: true`, `runAsUser: 65532`, `runAsGroup: 65532`, `readOnlyRootFilesystem: true`, `allowPrivilegeEscalation: false`, `capabilities: {drop: ["ALL"]}`, `hostPID: false`, `hostNetwork: false`.
  - 읽기 전용 볼륨 마운트 (원시 `/dev/sdX` 디바이스 노드는 마운트하지 않음!):
    - `/sys` → `/host/sys` (`readOnly: true`)
    - `/run/udev/data` → `/host/udev` (`readOnly: true`)
    - `/dev/disk` → `/host/dev-disk` (`readOnly: true`, `os.Readlink`로 `by-id`/`by-partlabel`/`by-label` 심볼릭 링크 타겟명만 파싱)
    - `/var` → `/host/var` (`readOnly: true`, `mountPropagation: HostToContainer` — 컨테이너 내부 `/proc/self/mountinfo`만으로 호스트 `/var` `EPHEMERAL` 루트 디스크의 `major:minor` 및 `/var/mnt/*` 라이브 마운트 상태를 완벽히 식별!)
- **동작**: `15s` 주기(및 마운트 변화 감지 시 즉시)로 노드 물리 디스크 목록을 JSON 직렬화해 `ConfigMap/ark-system/ark-node-disks-<nodeName>`(`labels: {"ark.cloud/node-disks": "true"}`)에 패치하고, `ClusterSyncer`가 이를 인메모리 캐시로 동기화하여 `ListNodeDisks`가 `< 1ms`에 응답한다.

### 6.2 4중 하드웨어 안전 불변식 (`OS_PROTECTED` & 상호배제)

1. **`DISK_CLASSIFICATION_OS_PROTECTED` 판정 (4중 벨트-서스펜더 — 하나라도 참이면 영구 잠금)**:
   - (a) `/proc/self/mountinfo`에서 `/host/var`(`EPHEMERAL`) 또는 `/system/state`를 뒷받침하는 `major:minor`의 부모 블록 디바이스,
   - (b) `/host/dev-disk/by-partlabel/{EFI,BIOS,BOOT,META,STATE,EPHEMERAL,CIDATA}` 또는 `by-label/{EFI,BOOT,STATE,EPHEMERAL,CIDATA}`가 가리키는 파티션의 부모 디스크,
   - (c) `/sys/block/<dev>/ro == "1"` 또는 `size_bytes < 1 GiB`,
   - (d) 해당 노드의 유일한 물리 디스크(`len(nodePhysicalDisks) <= 1`).
2. **상호배제 (`DiskMutualExclusion`)**:
   - `ProvisionNodeDisk`는 `gitengine.Lease` 아래에서 대상 디스크가 현재 실시간 인벤토리상 `DISK_CLASSIFICATION_FREE_RAW`(`partition_count == 0 && filesystem == "" && mountpoint == ""`)이고 `storage/infra/claims/<node>--<disk>.yaml`이 없을 때만 클레임을 커밋한다.
   - 따라서 `Local`/`Longhorn`이 클레임한 디스크는 절대 `Rook-Ceph` `CephCluster` 디바이스 목록에 들어갈 수 없고, `Rook-Ceph`가 클레임한 디스크는 절대 포맷·마운트될 수 없다.

### 6.3 OS 재설치 없는 라이브 프로비저닝 실행 흐름 (Longhorn vs Rook-Ceph)

```mermaid
flowchart LR
    FREE["FREE_RAW 디스크 선택<br/>(예: /dev/sdb, OS_PROTECTED 아님)"] --> CHOICE{"HCI 타겟"}
    CHOICE -->|"Local-Path / Longhorn"| TALOS{"클러스터 내<br/>Talos API 설정?"}
    TALOS -->|"예 (v0.4.0 기본 / Secret 존재)"| AUTO["Talos gRPC ApplyConfiguration(NO_REBOOT)<br/>UserVolumeConfig(!system_disk) + extraMounts<br/>-> /var/mnt/ark-sdb 자동 XFS 마운트"]
    TALOS -->|"아니오 (기존 v0.3.2 노드)"| GUIDE["응답에 무재부팅 패치 YAML + 명령어 반환<br/>(AWAITING_TALOS_MOUNT)<br/>운영자 1줄 실행 즉시 ark-disk-probe 감지"]
    AUTO --> LH["state.git 커밋:<br/>longhorn 활성화 / local-path-config 갱신<br/>+ StorageClass 생성"]
    GUIDE --> LH

    CHOICE -->|"Rook-Ceph OSD"| CEPH["Talos 패치 불필요 (100% 클러스터 내부)<br/>디스크 미포맷 Raw 유지 + storage 노드 레이블<br/>1) ./storage/infra: rook-ceph 활성화 + StorageClass<br/>2) ./storage/clusters: CephCluster(useAllDevices:false)<br/>단일노드 size=1 / 3+노드 HA size=3"]
```

#### (1) Local-Path / Longhorn 라이브 포맷·마운트 (`HCI_PROVISION_TARGET_LOCAL_PATH | LONGHORN`)
- 생성되는 무재부팅 Talos `v1.9.5` 패치(`guided_talos_patch_yaml` 및 자동 적용 페이로드 — Talos 내장 CEL **`!system_disk`** 가드 필수 포함!):
  ```yaml
  machine:
    kernel:
      modules:
        - name: iscsi_tcp
        - name: configfs
    kubelet:
      extraMounts:
        - destination: /var/mnt/ark-sdb
          type: bind
          source: /var/mnt/ark-sdb
          options:
            - bind
            - rshared
            - rw
  ---
  apiVersion: v1alpha1
  kind: UserVolumeConfig
  name: ark-sdb
  provisioning:
    diskSelector:
      match: '!system_disk && disk.dev_path == "/dev/sdb"'
    filesystem:
      type: xfs
  ```
- **신규 `v0.4.0` 설치 이미지 개선 (`ark-os-image/talos/*.yaml` & `pkg/installer/talos.go`)**:
  - 설치 시 기본 커널 모듈에 `iscsi_tcp`, `configfs`를 포함하고, `machine.kubelet.extraMounts`에 `/var/lib/longhorn` 및 `/var/mnt`(`bind, rshared, rw`)를 기본 탑재하며, `machine.features.kubernetesTalosAPIAccess`를 `ark-system`의 `ark-control-plane` ServiceAccount에만 한정 활성화해 신규 클러스터에서는 100% 클릭 한 번으로 라이브 마운트까지 자동 완결되게 한다.
- **Longhorn 클러스터 설정**:
  - `HelmRelease/longhorn-system/longhorn` 활성화(`suspend: false`, `defaultSettings.defaultDataPath: /var/mnt/ark-sdb` 또는 노드별 `node.longhorn.io/default-disks-config` 어노테이션 및 `nodes.longhorn.io` CR 디스크 등록).
  - 단일 노드 랩(`singleNodeCluster == true`)에서는 `numberOfReplicas: "1"`, 3대 이상 스토리지 노드에서는 `"3"`으로 `StorageClass`(`longhorn-rwx`)를 생성한다.

#### (2) Rook-Ceph 미포맷 Raw OSD 확장 (`HCI_PROVISION_TARGET_ROOK_CEPH`)
- **Talos 호스트 패치나 재부팅이 전혀 필요 없다** (`rook-ceph` 네임스페이스 `privileged` PSA 아래에서 OSD Prepare Job이 `/dev/sdb` 원시 블록 디바이스에 직접 BlueStore를 구성).
- 단일 `CommitWithLeaseCheck`에서 방출하는 Git 매니페스트:
  1. 대상 노드에 `node-role.cloudos.io/storage: "true"` 레이블 보장 (`tenants/system/node-roles/<node>/manifest.yaml`).
  2. `storage/infra/backends/rook-ceph.yaml`: `suspend: false`.
  3. `storage/infra/claims/<node>--sdb.yaml`: `claimed_by: rook-ceph`.
  4. `storage/clusters/rook-ceph-cluster.yaml` (`CephCluster/rook-ceph/rook-ceph`):
     - **`spec.storage.useAllNodes: false`**, **`spec.storage.useAllDevices: false`** 고정 (선택된 클레임 디스크 외 자동 점유 절대 금지!).
     - `spec.storage.nodes`: 클레임된 `(nodeName, devName/stableById)` 목록만 명시.
     - **단일 노드 랩(`storageNodes < 3`) 프로필**: `mon: {count: 1, allowMultiplePerNode: true}`, `mgr: {count: 1, allowMultiplePerNode: true}`.
     - **다중 노드 HA(`storageNodes >= 3`) 프로필**: `mon: {count: 3, allowMultiplePerNode: false}`, `mgr: {count: 2, allowMultiplePerNode: false}`.
  5. `storage/clusters/rook-ceph-blockpool.yaml` (`CephBlockPool/rook-ceph/ark-ceph-blockpool`):
     - 단일 노드 랩: `failureDomain: osd`, `replicated: {size: 1, requireSafeReplicaSize: false}`.
     - 3+ 노드 HA: `failureDomain: host`, `replicated: {size: 3, requireSafeReplicaSize: true}`.
  6. `storage/infra/pools/<pool-name>.yaml` (`StorageClass`, `provisioner: rook-ceph.rbd.csi.ceph.com`, `allowVolumeExpansion: true`, CSI provisioner/node secret 파라미터 연결).

---

## 7. 최소 권한 RBAC 추가 명세 (`deploy/k8s/rbac.yaml` & `ark-core.yaml`)

> [!WARNING]
> 클러스터 전역 와일드카드(`*`)나 전체 네임스페이스 `secrets` 읽기 권한은 절대 부여하지 않는다. 네임스페이스가 고정된 권한은 모두 해당 네임스페이스의 `Role`/`RoleBinding`으로 격리한다.

| 스코프 / 리소스 | 대상 네임스페이스 | API Group & Resources | Verbs (`resourceNames` 제한) | 용도 |
| :--- | :--- | :--- | :--- | :--- |
| `ClusterRole/ark-control-plane` (확장) | Cluster | `storage.k8s.io`: `storageclasses` | `get, list, watch, create, update, patch, delete` *(DryRun 및 마이그레이션 `prune: disabled` 스탬핑 포함)* | Day-2 `StoragePool` 검증·인계 |
| `ClusterRole/ark-control-plane` (확장) | Cluster | `storage.k8s.io`: `csidrivers`, `volumeattachments` | `get, list, watch` | CSI 어댑터 Ready 판정 |
| `ClusterRole/ark-control-plane` (확장) | Cluster | `helm.toolkit.fluxcd.io`: `helmreleases`<br>`ceph.rook.io`: `cephclusters`, `cephblockpools`<br>`longhorn.io`: `nodes` | `get, list, watch` *(+ 마이그레이션용 `helmreleases` `patch`는 각 CSI 네임스페이스 `Role`로 한정 가능)* | 백엔드 상태 실시간 감시 |
| `ClusterRole/ark-control-plane` (확장) | Tenant NS | `""`: `secrets` *(또는 테넌트 생성 시 Role, 단 Impersonation DryRun 및 `<vm>-cloudinit` 생성·삭제용)* | `create, update, patch, delete` *(컨트롤 플레인은 임의 시크릿 `list/watch` 금지! `get`도 `<vm>-cloudinit` 또는 전용 네임스페이스 Role로만 수행)* | `cloudInitNoCloud` `SecretRef` 전용 쓰기/삭제 (`list/watch` 미부여로 타 시크릿 열람 차단!) |
| `Role/ark-flux-kustomization-reader` (확장) | `flux-system` | `kustomize.toolkit.fluxcd.io`: `kustomizations`<br>`notification.toolkit.fluxcd.io`: `receivers` | `patch` on `resourceNames: ["ark-tenants", "ark-storage-infra", "ark-storage-clusters"]` *(절대 `ark-static-infra` 미포함!)* | Day-2 스토리지 커밋 즉시 Flux 재조정 |
| `Role/ark-images-manager` (신규) | `ark-images` | `cdi.kubevirt.io`: `datavolumes`, `datasources`<br>`upload.cdi.kubevirt.io`: `uploadtokenrequests`<br>`""`: `persistentvolumeclaims`, `configmaps` | `get, list, watch, create, update, patch, delete` (`uploadtokenrequests`는 `create`) | Glance 골든 이미지 업로드·URL 임포트·OCI 카탈로그 관리 |
| `Role/ark-cdi-ca-reader` (신규) | `cdi` | `""`: `configmaps`, `secrets` | `get` on `resourceNames: ["cdi-uploadproxy-signer-bundle"]` | `cdi-uploadproxy` 내부 TLS CA 검증 |
| `Role/ark-democratic-csi-secrets` (신규) | `democratic-csi` | `""`: `secrets` | `get, create, update, patch, delete` | iSCSI/SAN 드라이버 설정 시크릿(Git 외부 격리) |
| `Role/ark-disk-probe-writer` (신규, `SA/ark-disk-probe`) | `ark-system` | `""`: `configmaps` | `get, create, update, patch` | 노드별 읽기 전용 물리 디스크 인벤토리 보고 (`ark-control-plane`은 `ark-system` `configmaps` `get, list, watch`만 보유) |

---

## 8. `everystate@0.4.6` TLA+ 정형 검증 결과

실행 환경: 번들 `bun 1.4.5` + `everystate@0.4.6` (Rust 멀티워커 BFS 엔진, 8 workers).

### 8.1 모델 검증 요약표 (정상 검증 Exit `0` + 변이 반례 검증 Exit `12` + `conform` 트레이스 Exit `0`)

| 명세 파일 | 검증 불변식 수 | 생성 상태 수 (Transitions) | 고유 상태 수 (Distinct States) | 탐색 깊이 (Depth) | 종료 코드 | `conform` 트레이스 검증 |
| :--- | :---: | ---: | ---: | :---: | :---: | :--- |
| **[ImageLifecycle.tla](../specs/tla/ImageLifecycle.tla)** ([.cfg](../specs/tla/ImageLifecycle.cfg)) | **10개** | `203,240` | **`44,449`** | `17` | **`0` (PASS)** | 3종 전체 Exit `0` (`6`, `8`, `7` obs) |
| **[StorageDay2.tla](../specs/tla/StorageDay2.tla)** ([.cfg](../specs/tla/StorageDay2.cfg)) | **9개** | `171,378,620` | **`15,615,520`** | `28` | **`0` (PASS)** | 3종 전체 Exit `0` (`8`, `11`, `7` obs) |

### 8.2 음성 변이(Negative Mutation) 버그 검출 증명 (`7 / 7` Exit `12`)

| 대상 명세 | 변이 ID 및 제거/주입한 결함 | 검출된 위반 불변식 | 반례 깊이 | 종료 코드 |
| :--- | :--- | :--- | :---: | :---: |
| `ImageLifecycle.tla` | **IMUT-1**: `BeginDeleteImage`에서 `activeClones[i] = 0` 가드 제거 (클론 중 골든 이미지 삭제) | `VMNeverClonesUnreadyImage` / `NoDeleteDuringActiveClone` | `5` | **`12`** |
| `ImageLifecycle.tla` | **IMUT-2**: `CreateImageFromUrl`에서 `uClass # "MetadataOrClusterInternal"` SSRF 차단 제거 (`169.254.169.254` 허용) | `SSRFMetadataNeverImported` | `2` | **`12`** |
| `ImageLifecycle.tla` | **IMUT-3**: `AbortOrDisconnectUpload`에서 업로드 끊김 시 `dvExists` 정리 누락 (고아 PVC 누수) | `NoOrphanUploadOrFailedVolumes` | `3` | **`12`** |
| `StorageDay2.tla` | **SMUT-1**: `ReconcileStage1Bootstrap`에서 `IfNotPresent` 가드 제거 (`ark-stage-1-csi-git`이 `local-path` 기본 풀을 덮어씀) | `ExactlyOneDefaultPool` | `6` | **`12`** |
| `StorageDay2.tla` | **SMUT-2**: `ProvisionDiskForRookCeph`에서 `~IsOSDisk(d)` 및 `FREE_RAW` 가드 제거 (OS 부팅 디스크 `/dev/sda` OSD 점유) | `OSDiskNeverClaimedOrMutated` | `2` | **`12`** |
| `StorageDay2.tla` | **SMUT-3**: `ProvisionDiskForRookCeph`에서 상호배제 가드 제거 (Longhorn이 마운트한 디스크를 Ceph가 중복 점유) | `DiskMutualExclusion` | `3` | **`12`** |
| `StorageDay2.tla` | **SMUT-4**: `ReconcileStorageClusters`에서 `crdInstalled["rook-ceph"]` 선행 조건 제거 (단일 `./storage` Kustomization CRD 데드락 재현) | `CephClusterNeverAppliesBeforeCRD` | `3` | **`12`** |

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

1. **PR 1 — `ark-planning` (`Phase 6 spec & TLA+ suites`)**:
   - 본 설계서(`docs/phase6-glance-day2-storage.md`) 및 `specs/tla/{ImageLifecycle,StorageDay2}.{tla,cfg}`, `specs/tla/traces/{image_01..03,storage_01..03}.ndjson` 등재, `specs/tla/manifest.json` 스위트 추가 및 CI `everystate@0.4.6` 통과.
2. **PR 2 — `ark-proto` (`v0.4.0 additive ImageService, StorageAdminService, CloudInitConfig`)**:
   - `common.proto`, `workload.proto`, `storage.proto` 가산 필드 및 `image.proto`, `storage_admin.proto` 추가 → `buf lint` & `buf breaking --against '.git#branch=main'` 통과 및 Go/TS 스텁 생성.
3. **PR 3 — `ark-os-image` (`Stage 1/2/3 Flux ownership split, PSA labels, ark-images, ark-disk-probe, dagverify`)**:
   - Stage 1: 4개 CSI `Namespace` `privileged` PSA 추가, 4개 대기 `HelmRelease` 제거(`state.git` 이관), `StorageClass/local-path` & `ConfigMap/local-path-config`에 `ssa: IfNotPresent` + `prune: disabled` 부여, `PVC/ark-state-git`에 `storageClassName: local-path` 명시.
   - Stage 2: `bootstrap/stage-2-kubevirt/ark-images.yaml`(`Namespace/ark-images` + `ClusterRole/ark-cdi-image-cloner` + `RoleBinding/allow-tenant-clones`) 추가.
   - Stage 3: `receiver.yaml`에 `ark-storage-infra`(`./storage/infra`) & `ark-storage-clusters`(`./storage/clusters`) 추가, `ark-core.yaml`에 `DaemonSet/ark-disk-probe` 및 최소 권한 RBAC 추가, `talos/*.yaml` & `pkg/installer/talos.go`에 `iscsi_tcp`/`configfs`·`/var/mnt` `extraMounts` 반영, `pkg/dagverify` 검증 규칙 동기화.
4. **PR 4 — `ark-control-plane` (`VPC/Subnet existence validator fix + ImageService + StorageAdminService + disk-probe + conform tests`)**:
   - `Validator` `vpcExistsForTenant`/`subnetExistsForTenant` 즉시 수정(미존재 `"vpc-prod"` `VPC_NOT_FOUND` 차단).
   - `pkg/images` (`ImageService`, `64 KiB` `cdi-uploadproxy` 스트리밍 프록시, `36 KiB` 매직 헤더 검증, 3계층 SSRF 가드, 연결 끊김 고아 DV 정리) + `BuildVirtualMachineYAML`(`dataVolumeTemplates` & SHA-512 `$6$` `cloudInitNoCloud` `SecretRef`).
   - `pkg/storageadmin` (`EnsureStorageInfraSeed`, `StorageAdminService` Stage 1 백엔드/풀/원자적 기본 풀 전환/안전 가드 + Stage 2 `--mode=disk-probe`, 4중 `OS_PROTECTED`, Talos 자동/가이드 라이브 마운트, Rook-Ceph 단일노드/HA 렌더러) + `ImageLifecycle`/`StorageDay2` Go `conform` 테스트.
5. **PR 5 — `ark-web-console` (`nginx streaming upload + NetworksView ovn-cluster fix + Images Catalog + Cloud-Init + Storage Stage 1/2 UI`)**:
   - `nginx/default.conf.template` `/api/v1/images/[^/]+/upload` 무버퍼 스트리밍 블록 추가.
   - `NetworksView.tsx` `"vpc-prod"` 폴백 제거 → `"ovn-cluster"` 기본값 및 Target VPC 드롭다운 추가.
   - Chart Designer Zero-Green 목업(`Shared/ark-design/mockups/phase6/`) 기준 `ImagesView`, `CreateWorkloadDrawer`(카탈로그+`cloud-init`), `StorageView`(CSI 백엔드 스트립, 풀 추가/기본 풀 전환, 노드 물리 디스크 HCI 확장) 구현.
6. **Live E2E Verification Gate (`VM 2072 ark-lab-01`, `https://192.168.200.72:30443`)**:
   - `Skillet` 통해 VM `2072`에 최신 백엔드·프런트엔드 배포 및 테스트용 빈 보조 디스크 연결(OS 디스크 `/dev/sda` 보호 잠금 확인) → (1) 서브넷(`ovn-cluster`) + `cloud-init` VM 생성 후 실제 **`Running` 부팅 완료** 확인, (2) 브라우저 파일 직접 업로드·URL 임포트·OCI 등록 3경로 동작 및 카탈로그 클론 VM `Running` 확인, (3) 대기 CSI 활성화·풀 추가·`DEFAULT` 풀 원자적 전환(`ark-state-git`/`ark-tls-ca` 정상 유지) 및 빈 보조 디스크 HCI 확장 검증.

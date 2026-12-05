# Ark Phase 5 (P5-2 ~ P5-5) 사전 아키텍처 설계 및 TLA+ 정형 검증 명세

- **문서 경로:** `docs/PHASE5_DESIGN.md`
- **검증 스펙 경로:**
  - `../specs/tla/StagedTransaction.tla` (`.cfg`)
  - `../specs/tla/CherryPickRestore.tla` (`.cfg`)
- **대상 레포지토리:** `ark-planning`, `ark-proto`, `ark-control-plane`, `ark-plugins` (`ai-jev-mcp`), `ark-web-console`
- **설계 원칙:** Contract-First (`buf breaking` 무중단 하위 호환), Zero-DB Invisible Bare GitOps (`state.git`), ConnectRPC Server Streaming 전용 (클라이언트 인터벌 폴링 금지), Zero-Green Electric Violet (`DESIGN.md`), `pstack` `no-comments` 규칙, `everystate@0.4.6` 선행 모델 검증 및 `conform` 트레이스 정합성 보장.

---

## 1. 현행 코드베이스 그라운딩 진단 및 핵심 보완 포인트

실제 `ark-proto` (`v0.2.0`), `ark-control-plane` (`v0.2.1`), `ark-web-console` (`v0.2.1`), `ark-plugins` (`v0.1.0`) 코드를 전수 확인하여 Phase 5 진입 시 즉시 터지는 구조적 결함 5건을 식별하고 본 설계에 반영했다.

1. **배치 내 상호 참조 검증 누락 (`ark-control-plane/pkg/validator/validator.go`):**
   - 현행 `ValidateOperations`는 `stagedIPs`, `stagedVLANs`, `stagedNames`만 누적하며, `preflightSubnet`의 VPC CIDR 포함 검사와 `preflightWorkload`의 `validateIPInSubnet`이 오직 `v.store`만 조회한다. 따라서 단일 배치에 `[CREATE VPC, CREATE SUBNET, CREATE VM]`을 함께 담으면 `subnet <name> not found`로 Stage 1에서 즉시 실패한다.
   - **해결:** 인메모리 **Staged Overlay Index (`stagedOverlay`)** 및 의존성 위상 정렬(`DELETE` 역순 -> `VPC` -> `SUBNET` -> `VOLUME` -> `VIRTUAL_MACHINE/POD` -> `FLOATING_IP`)을 도입한다.
2. **트랜잭션 검증-커밋 간 TOCTOU 및 다중 IP 락 순서 미정의 (`pkg/server/handlers.go`, `pkg/cache/store.go`):**
   - 현행 `applyTransaction`은 `ValidateOperations`(`HasIP` 단순 조회) 후 Git 커밋이 끝난 뒤에야 `applyOpToStore`에서 `_ = s.store.ReserveIP(...)`를 호출한다. 동시 요청 2건이 동일 IP로 동시에 `ValidateOperations`를 통과해 이중 할당될 수 있다.
   - **해결:** Stage 1에서 요청 배치의 신규 IP 전체를 정규화된 사전순(`netip.Addr` 오름차순)으로 정렬해 `Store.ReserveBatchIPs`로 원자적(all-or-nothing) 선점하고, Stage 2 Dry-Run 또는 Stage 3 Git 커밋 실패 시 `defer releaseOnAbort()`로 선점 락만 즉시 해제한다.
3. **실행 중 워크로드 IP 변경 시 조기 락 해제 레이스 (`CherryPickRestore.tla` `MaxRevs=5` 반례로 발견):**
   - 현행 `handlers.go:1144`는 워크로드 업데이트 커밋 직후 `ReleaseIPsByOwner(existing.Id)`로 기존 IP를 즉시 풀어버린다. Watchdog 리컨실리에이션 중 다른 VM이 그 기존 IP를 선점한 뒤 업데이트가 실패해 롤백되면 두 VM이 동일 IP를 점유(`NoDoubleIPAllocation` 위반)한다.
   - **해결:** **Dual-Hold IP Reservation** 도입 — 실행 중인 워크로드의 NIC IP가 `oldIP -> newIP`로 바뀔 때(NIC Rewire 및 Cherry-Pick 포함) `Reconciling` 동안 두 IP 락을 모두 유지하고, Watchdog 성공 시 `oldIP` 해제, 롤백 시 `newIP` 해제한다.
4. **Watchdog 업데이트 롤백의 전체 트리 덮어쓰기 버그 (`pkg/watchdog/watchdog.go:445`):**
   - 현행 `CompleteSafeRollback`은 `Update` 실패 시 `w.engine.RestoreToRevision(..., op.PrevRevID, ...)`를 호출해 `state.git` 전체 트리를 과거 커밋으로 되돌린다. 그 사이 다른 테넌트/리소스가 커밋한 변경까지 유실된다.
   - **해결:** P5-2 배치 Watchdog과 P5-4 Cherry-Pick 모두 현재 `HEAD` 트리 위에서 대상 리소스 디렉토리(`tenants/<tenant>/<kind>/<name>/manifest.yaml`)만 수정·삭제하는 **경로 한정 전진 커밋(Path-Scoped Forward Commit)** 으로 통일한다.
5. **`ai-jev-mcp` 스펙 불일치 및 클러스터 컨텍스트 부재 (`ark-plugins/ai-jev-mcp/pkg/compiler/compiler.go`):**
   - 현행 정규식 컴파일러는 `spec.ghostPreview` 같은 비표준 키를 넣고 Subnet의 `vpc_id`나 VM의 `nics`를 채우지 않아 `StandaloneDryRunner`를 통과하지 못한다.
   - **해결:** `TransactionService.CompileIntent` 브리지를 통해 컨트롤 플레인이 테넌트 읽기 전용 토폴로지 요약(`TenantContext`)을 `ai-jev-mcp`에 전달하고, **Gemini Decision Engine** (`generateContent` + `responseSchema`) 및 개선된 결정론적 폴백 컴파일러가 `ark-control-plane` 매니페스트 규격과 100% 일치하는 `TransactionOperation[]`만 생성하도록 강제한다.

---

## 2. 영역별 구조 대안 비교 및 결정 근거

각 기능에 대해 구조적으로 다른 후보 설계를 비교하고, 가장 작은 공개 표면(Smallest Public Surface)과 불변식 강제력을 기준으로 최종안을 확정했다.

### 2.1 후보 아키텍처 기능 비교표

| 비교 항목 | 채택안 (Unified Core Contract) | 대안 B (임시 브랜치 / 개별 전용 서비스 분리) | 대안 C (클라이언트 주도 조합 / 브라우저 직접 호출) |
| :--- | :---: | :---: | :---: |
| `buf breaking` 무중단 하위 호환 | ✓ | ✓ | ✓ |
| 기존 7개 코어 서비스 표면 유지 (신규 서비스 증식 억제) | ✓ | — | ✓ |
| 배치 내 VPC+Subnet+VM 교차 참조 `<1ms` 검증 | ✓ | — | — |
| 부분 실패 시 IP 락 누수 원천 차단 | ✓ | — | — |
| 무관한 실행 중 VM 무변경 보장 (Forward Scoped Commit) | ✓ | — | — |
| 브라우저 Gemini API 키 비노출 및 서버 측 `STAGED` 강제 | ✓ | ✓ | — |
| 오프라인/에어갭 클러스터 결정론적 폴백 지원 | ✓ | — | — |

### 2.2 기능별 대안 기각 사유
1. **P5-2 (Staged Transaction):**
   - *기각된 대안:* `state.git` 내부에 `draft/<session-id>` 임시 Git 브랜치를 생성해 스테이징하는 방식 -> 브라우저 이탈 시 고아 브랜치 GC가 필요하고 HA `Lease` 쓰기 경합을 불필요하게 유발함.
   - *채택안:* 초안 큐(`draftQueue`)는 클라이언트 `TransactionStore`가 보유하고, 서버는 무상태 `ValidateTransaction(STAGED)`(인메모리 `stagedOverlay` + K8s Server-Side Dry-Run) 및 단일 원자적 `CommitTransaction(STAGED)`만 처리.
2. **P5-3 (`ovn-trace` & NIC Rewiring):**
   - *기각된 대안:* NIC 재연결 시 `WorkloadService.UpdateWorkload` 전체 스펙을 프론트엔드에서 재조립해 덮어쓰는 방식 -> 동시 볼륨/스펙 변경을 덮어쓸 위험이 있고 서브넷 자동 IP 할당 원자성이 깨짐.
   - *채택안:* `NetworkService.RewireWorkloadNic`이 서버에서 대상 NIC 하나만 교체·빈 IP 자동 할당 후 내부 `applyTransaction` 파이프라인(IMMEDIATE 또는 STAGED 초안 반환)을 재사용. `TracePacket`은 `PacketTracer` 인터페이스 뒤에 `StandaloneSimulator`와 `KubeOVNTracer`를 완전 격리.
3. **P5-4 (Time-Machine & Cherry-Pick Restore):**
   - *기각된 대안:* 과거 커밋에 대해 `git cherry-pick` / patch diff 역적용 -> 중간 커밋과 텍스트 충돌이 나고 삭제된 리소스 복원 시 현재 점유된 IP 충돌을 잡지 못함.
   - *채택안:* `state.git`의 과거 리비전 트리에서 `tenants/<tenant>/<kind>/<name>/manifest.yaml` 단일 블롭만 읽어 현재 `HEAD` 및 활성 `ipLocks` 대비 Stage 1/2 Dry-Run 통과 후 현재 `HEAD` 위에 단일 디렉토리 전진 커밋 수행.
4. **P5-5 (`Jev` Gemini Decision Engine):**
   - *기각된 대안 1:* 웹 콘솔에서 Gemini REST API를 직접 호출 -> 브라우저에 `GEMINI_API_KEY` 노출, 에어갭/프록시 제어 불가.
   - *기각된 대안 2:* 별도 8번째 `JevService` 신규 추가 -> 코어 프로토콜 표면이 커지고 결국 `TransactionService.ValidateTransaction`을 한 번 더 왕복 호출해야 함.
   - *채택안:* `TransactionService.CompileIntent` 단일 RPC 추가. `ark-control-plane`이 인메모리 `TenantContext`를 주입해 내부 MCP(`ai-jev-mcp`)를 호출하고, 반환 즉시 서버에서 `mode=STAGED`, `auto_commit=false` 강제 및 Stage 1/2 Dry-Run까지 마친 결과를 한 번에 반환.

---

## 3. `ark-proto` 하위 호환 계약 설계 (`buf breaking` 통과 보장)

기존 필드 번호·타입·메서드 시그니처를 일절 변경하지 않고 신규 enum 값, 선택적 확장 필드, 신규 RPC만 추가한다.

### 3.1 `proto/ark/v1/common.proto` 확장
```protobuf
enum ActionType {
  // ... 기존 0..17 유지 ...
  ACTION_TYPE_MANUAL_ROLLBACK = 17;
  ACTION_TYPE_CHERRY_PICK_RESTORE = 18;
  ACTION_TYPE_REWIRE_NIC = 19;
  ACTION_TYPE_STAGED_BATCH_COMMIT = 20;
}
```

### 3.2 `proto/ark/v1/transaction.proto` 확장 (P5-2 & P5-5)
```protobuf
enum DecisionEngineSource {
  DECISION_ENGINE_SOURCE_UNSPECIFIED = 0;
  DECISION_ENGINE_SOURCE_GEMINI = 1;
  DECISION_ENGINE_SOURCE_DETERMINISTIC_FALLBACK = 2;
}

message ValidateTransactionResponse {
  bool valid = 1;
  ValidationTiming timing = 2;
  repeated OperationValidationResult results = 3;
  repeated string execution_order_ids = 4;
  string head_revision_id = 5;
}

message CommitTransactionRequest {
  TransactionMode mode = 1;
  string comment = 2;
  repeated TransactionOperation operations = 3;
  string expected_head_revision_id = 4;
}

message GhostResourceDiff {
  string operation_id = 1;
  OperationAction action = 2;
  ResourceKind kind = 3;
  string target_name = 4;
  string preview_summary = 5;
  repeated FieldDelta deltas = 6;
}

message GhostBlueprintPreview {
  bool staged_only = 1;
  bool auto_commit = 2;
  bool requires_confirmation = 3;
  string decision_summary = 4;
  repeated string reasoning_tags = 5;
  repeated GhostResourceDiff resource_diffs = 6;
}

message CompileIntentRequest {
  string tenant_id = 1;
  string prompt = 2;
}

message CompileIntentResponse {
  TransactionMode mode = 1;
  string comment = 2;
  repeated TransactionOperation operations = 3;
  GhostBlueprintPreview ghost_preview = 4;
  ValidateTransactionResponse validation = 5;
  DecisionEngineSource engine_source = 6;
  string model_id = 7;
  string fallback_reason = 8;
}

service TransactionService {
  rpc ValidateTransaction(ValidateTransactionRequest) returns (ValidateTransactionResponse);
  rpc CommitTransaction(CommitTransactionRequest) returns (CommitTransactionResponse);
  rpc CompileIntent(CompileIntentRequest) returns (CompileIntentResponse);
}
```

### 3.3 `proto/ark/v1/network.proto` 확장 (P5-3)
```protobuf
message TopologyNode {
  string id = 1;
  string kind = 2;
  string label = 3;
  string primary_addr = 4;
  string secondary_addr = 5;
  string status = 6;
  map<string, string> metadata = 7;
  ResourceRelations relations = 8;
}

message TopologyEdge {
  string id = 1;
  string source_id = 2;
  string target_id = 3;
  string label = 4;
  string nic_name = 5;
  uint32 vlan_id = 6;
}

enum TraceVerdict {
  TRACE_VERDICT_UNSPECIFIED = 0;
  TRACE_VERDICT_ALLOW = 1;
  TRACE_VERDICT_DROP = 2;
  TRACE_VERDICT_REJECT = 3;
  TRACE_VERDICT_REDIRECT_SNAT = 4;
  TRACE_VERDICT_UNREACHABLE = 5;
}

enum TraceHopKind {
  TRACE_HOP_KIND_UNSPECIFIED = 0;
  TRACE_HOP_KIND_SOURCE_PORT = 1;
  TRACE_HOP_KIND_LOGICAL_SWITCH = 2;
  TRACE_HOP_KIND_ACL = 3;
  TRACE_HOP_KIND_LOGICAL_ROUTER = 4;
  TRACE_HOP_KIND_NAT_GATEWAY = 5;
  TRACE_HOP_KIND_DESTINATION_PORT = 6;
  TRACE_HOP_KIND_PHYSICAL_UPLINK = 7;
}

message TraceHop {
  uint32 index = 1;
  TraceHopKind kind = 2;
  string datapath_name = 3;
  string node_id = 4;
  RuleDirection direction = 5;
  string matched_rule_id = 6;
  string matched_flow = 7;
  TraceVerdict verdict = 8;
  uint32 simulated_latency_us = 9;
  string detail = 10;
}

message TracePacketRequest {
  string tenant_id = 1;
  string source_workload_id = 2;
  string source_nic_name = 3;
  string destination_workload_id = 4;
  string destination_ip = 5;
  string protocol = 6;
  uint32 destination_port = 7;
}

message TracePacketResponse {
  TraceVerdict final_verdict = 1;
  string summary = 2;
  repeated TraceHop hops = 3;
  string engine_mode = 4;
  uint32 duration_ms = 5;
}

message RewireWorkloadNicRequest {
  string tenant_id = 1;
  string workload_id = 2;
  string nic_name = 3;
  string target_subnet_id = 4;
  string ip_address = 5;
  TransactionMode mode = 6;
  bool dry_run_only = 7;
}

message RewireWorkloadNicResponse {
  Workload workload = 1;
  string allocated_ip = 2;
  TransactionOperation staged_operation = 3;
  ValidateTransactionResponse validation = 4;
  MutationReceipt receipt = 5;
}

service NetworkService {
  // ... 기존 11개 RPC 유지 ...
  rpc TracePacket(TracePacketRequest) returns (TracePacketResponse);
  rpc RewireWorkloadNic(RewireWorkloadNicRequest) returns (RewireWorkloadNicResponse);
}
```

### 3.4 `proto/ark/v1/activity.proto` 확장 (P5-4, 무순환 Import 보장)
> `transaction.proto`가 이미 `activity.proto`를 import하므로 순환 참조를 피하기 위해 `activity.proto`는 `common.proto`와 `google/protobuf/timestamp.proto`만 import한다.

```protobuf
enum SnapshotDiffState {
  SNAPSHOT_DIFF_STATE_UNSPECIFIED = 0;
  SNAPSHOT_DIFF_STATE_UNCHANGED = 1;
  SNAPSHOT_DIFF_STATE_MODIFIED_SINCE = 2;
  SNAPSHOT_DIFF_STATE_DELETED_SINCE = 3;
}

enum CherryPickRestoreAction {
  CHERRY_PICK_RESTORE_ACTION_UNSPECIFIED = 0;
  CHERRY_PICK_RESTORE_ACTION_CREATE = 1;
  CHERRY_PICK_RESTORE_ACTION_UPDATE = 2;
}

message ResourceStateEntry {
  string kind = 1;
  string id = 2;
  string name = 3;
  ResourceRelations relations = 4;
  string summary = 5;
  SnapshotDiffState diff_vs_head = 6;
  map<string, string> attributes = 7;
  repeated FieldDelta deltas_vs_head = 8;
}

message GetRevisionSnapshotResponse {
  string revision_id = 1;
  repeated ResourceStateEntry resources = 2;
  google.protobuf.Timestamp committed_at = 3;
  string title = 4;
  string actor = 5;
  string head_revision_id = 6;
}

message CherryPickImpact {
  string source_revision_id = 1;
  string head_revision_id = 2;
  string resource_kind = 3;
  string target_name = 4;
  CherryPickRestoreAction restore_action = 5;
  repeated FieldDelta deltas = 6;
  repeated string effects = 7;
  bool safe_dry_run_passed = 8;
  string conflict_code = 9;
  string blocker_reason = 10;
  ValidationTiming timing = 11;
}

message SimulateCherryPickRestoreRequest {
  string tenant_id = 1;
  string source_revision_id = 2;
  string resource_kind = 3;
  string target_name = 4;
}

message SimulateCherryPickRestoreResponse {
  CherryPickImpact impact = 1;
}

message ExecuteCherryPickRestoreRequest {
  string tenant_id = 1;
  string source_revision_id = 2;
  string expected_head_revision_id = 3;
  string resource_kind = 4;
  string target_name = 5;
}

message ExecuteCherryPickRestoreResponse {
  ActivityEvent restore_event = 1;
  MutationReceipt receipt = 2;
}

service ActivityService {
  rpc SimulateCherryPickRestore(SimulateCherryPickRestoreRequest) returns (SimulateCherryPickRestoreResponse);
  rpc ExecuteCherryPickRestore(ExecuteCherryPickRestoreRequest) returns (ExecuteCherryPickRestoreResponse);
}
```

---

## 4. 기능별 상세 모듈 경계, 핵심 타입 및 데이터 흐름

### 4.1 P5-2: Transactional Draft Cart (`TRANSACTION_MODE_STAGED`)

#### A. 모듈 경계
- `ark-control-plane/pkg/validator/overlay.go`: 배치 연산의 의존성 위상 정렬(`TopologicalSortOps`) 및 인메모리 오버레이(`stagedOverlay`) 구성.
- `ark-control-plane/pkg/cache/ip_batch.go`: 정렬된 다중 IP 원자적 선점(`ReserveBatchIPs`) 및 Dual-Hold 해제(`FinalizeReconcileIPs` / `RollbackReconcileIPs`).
- `ark-control-plane/pkg/watchdog/batch.go`: 다중 연산 배치 Watchdog (`StartBatch`, `CompleteBatchRollback` — 경로 한정 전진 롤백).
- `ark-web-console/src/store/transactionStore.ts` & `src/components/DraftCartDrawer.tsx`: 스테이징 장바구니 상태 및 Zero-Green Electric Violet 슬라이드오버 UI.

#### B. 핵심 실행 규칙 (교차 참조 & 락 순서 & 원자적 롤백)
1. **배치 위상 정렬 규칙 (`TopologicalSortOps`):**
   - 사용자가 장바구니에 `[VM 생성, Subnet 생성, VPC 생성]`처럼 역순으로 담아도 검증/커밋 시 결정론적으로 정렬한다:
     - `DELETE`: `FLOATING_IP(1) -> VIRTUAL_MACHINE/POD(2) -> VOLUME(3) -> SUBNET(4) -> VPC(5)`
     - `CREATE / UPDATE`: `VPC(6) -> SUBNET(7) -> VOLUME(8) -> VIRTUAL_MACHINE/POD(9) -> FLOATING_IP(10) -> NODE_ROLES/PLUGIN(11)`
     - 동일 우선순위 내에서는 입력 순서를 보존(stable sort)하고, `ValidateTransactionResponse.execution_order_ids`로 정렬된 `operation_id` 목록을 반환한다.
2. **Staged Overlay 검증 (`stagedOverlay`):**
   - `DELETE`된 기존 워크로드의 IP는 `releasedIPs`에 기록되어 같은 배치 안의 후속 `CREATE`가 재사용할 수 있다.
   - `CREATE VPC`는 `stagedVpcs[tenant+"/"+name] = cidrPrefix`에 등록되고, 후속 `CREATE SUBNET`이 이를 조회해 CIDR 포함 여부를 검증한다.
   - `CREATE SUBNET`은 `stagedSubnets[tenant+"/"+name] = {cidrPrefix, gatewayIP, vlanID}`에 등록되고, 후속 `CREATE VM/POD`의 `validateIPInSubnetWithOverlay`가 이를 조회해 대역/네트워크 주소/게이트웨이 충돌을 `<1ms`에 검증한다.
3. **다중 IP 예약 뮤텍스 획득/해제 순서 (`ReserveBatchIPs`):**
   - 배치 내 모든 신규 요구 IP(`IPClaim{IP, OwnerID, IsUpdateNewIP}`)를 추출해 `netip.Addr.Compare` 오름차순으로 정렬한 뒤 `Store.ipMu` 단일 임계구역 안에서 일괄 검사한다.
   - 단 하나라도 타 리소스가 점유 중이면 **아무 락도 변경하지 않고** 즉시 `IP_CONFLICT`를 반환한다(부분 획득 누수 `0%`).
   - Stage 1 통과 후 Stage 2(`ServerSideDryRunner`) 또는 Stage 3(`CommitBundle`)에서 에러가 발생하면 `releaseAbortClaims()`가 이번 배치에서 새로 잡은 `IPClaim`만 해제하고 기존 실행 중 리소스의 IP 락은 절대 건드리지 않는다.
   - **락 계층 순서:** `Store.ipMu` (단발성 try-lock 획득/해제) -> `Validator.DryRun` (락 미보유 I/O) -> `gitengine.Lease` (`ark-gitengine-lock`) 획득 -> `state.git` 단일 커밋 -> `gitengine.Lease` 해제 -> `Watchdog.StartBatch`. 교차 대기 사이클이 없어 데드락이 원천 불가능하다.
4. **Watchdog 배치 원자적 롤백 (`CompleteBatchRollback`):**
   - 배치 커밋 직전의 `preBatchRevID`를 기록한다.
   - 배치 내 어느 리소스라도 치명적 프로비저닝 실패(`OutcomeFatalError`)에 도달하면 배치 전체를 단일 전진 커밋으로 되돌린다:
     - 배치 내 `CREATE` 연산: `BundleOp{DeleteDir: dir}` + 신규 선점 IP 해제.
     - 배치 내 `UPDATE` / `DELETE` 연산: `preBatchRevID` 트리에서 해당 리소스의 `manifest.yaml` 바이트만 읽어 `BundleOp{Path: manifestPath, Content: prevBytes}`로 복원 + 기존 IP 유지(`newIP`만 해제).

#### C. Go 핵심 타입 스케치 (`pstack` `no-comments` 준수)
```go
package cache

type IPClaim struct {
	IP      string
	OwnerID string
}

type BatchReservation struct {
	NewlyLocked []IPClaim
	DualHeldOld []IPClaim
}

func (s *Store) ReserveBatchIPs(newClaims []IPClaim, oldRetained []IPClaim) (*BatchReservation, error)
func (s *Store) AbortBatchReservation(res *BatchReservation)
func (s *Store) FinalizeBatchReservation(res *BatchReservation)
```

```go
package watchdog

type BatchMember struct {
	OperationID string
	TenantID    string
	Kind        arkv1.ResourceKind
	Name        string
	Action      arkv1.OperationAction
	ClaimedIPs  []string
	PriorIPs    []string
	PriorYAML   []byte
}

type TrackedBatch struct {
	BatchID       string
	Origin        string
	PreBatchRevID string
	CommitRevID   string
	Members       []BatchMember
}
```

#### D. 프론트엔드 `TransactionStore` 및 Zero-Green Draft Cart UI 계약
```typescript
export interface GhostDraftState {
  prompt: string;
  comment: string;
  operations: TransactionOperation[];
  preview: GhostBlueprintPreview;
  validation: ValidateTransactionResponse;
  engineSource: DecisionEngineSource;
  modelId: string;
  fallbackReason: string;
}

export interface TransactionState {
  stagingMode: boolean;
  cartDrawerOpen: boolean;
  draftQueue: TransactionOperation[];
  ghostDraft: GhostDraftState | null;
  validating: boolean;
  committing: boolean;
  compilingIntent: boolean;
  lastValidation: ValidateTransactionResponse | null;
  lastError: string | null;
  setStagingMode: (enabled: boolean) => void;
  setCartDrawerOpen: (open: boolean) => void;
  addToDraft: (op: TransactionOperation) => void;
  updateDraftOp: (operationId: string, op: TransactionOperation) => void;
  removeFromDraft: (operationId: string) => void;
  clearDraft: () => void;
  clearValidation: () => void;
  validateOperations: (
    ops: TransactionOperation[],
    comment?: string,
    mode?: TransactionMode
  ) => Promise<ValidateTransactionResponse>;
  validateDraftQueue: (comment?: string) => Promise<ValidateTransactionResponse>;
  commitTransaction: (
    ops: TransactionOperation[],
    comment?: string,
    mode?: TransactionMode,
    expectedHeadRevisionId?: string
  ) => Promise<CommitTransactionResponse>;
  commitDraftQueue: (comment: string) => Promise<CommitTransactionResponse>;
  compileGhostIntent: (tenantId: string, prompt: string) => Promise<GhostDraftState>;
  promoteGhostToDraftCart: () => void;
  confirmAndCommitGhost: () => Promise<CommitTransactionResponse>;
  discardGhostDraft: () => void;
}
```
- **UI 디자인 토큰 계약 (`DESIGN.md` 준수):**
  - Top Bar 우측 `Audit History` 버튼 옆에 `[Draft Cart · N]` 토글 버튼 배치 (`N > 0`일 때 `#8b5cf6` Electric Violet `1px` 보더 + `JetBrains Mono` 카운트 배지).
  - 생성 드로어(`CreateWorkloadDrawer`, `NetworksView` Subnet 드로어, Storage 볼륨 생성) 하단에 `[Add to Draft Cart]` 보조 CTA(`border-[#8b5cf6] text-[#a78bfa]`)와 기존 `[Commit & Deploy]` 기본 CTA를 함께 제공해 기존 단일 즉시 커밋 플로우와 E2E 호환성 100% 유지.
  - `DraftCartDrawer` (`420px` 우측 슬라이드오버, `#18181b` 표면, `box-shadow: none`, `4px` radius):
    - 연산 카드 배지: `CREATE` (`rgba(56,189,248,0.12)` / `#38bdf8`), `UPDATE` (`rgba(139,92,246,0.12)` / `#a78bfa`), `DELETE` (`rgba(244,63,94,0.14)` / `#f43f5e`) — **초록색 사용 절대 금지**.
    - 큐 변경 시 자동 `validateDraftQueue()` 실행 -> 상단 배너에 `Stage 1+2 Dry-Run Passed` (`#38bdf8`) 또는 연산별 필드 충돌(`#f43f5e`) 표시 후 `[Commit Staged Batch (N)]` 활성화.

```mermaid
sequenceDiagram
    participant UI as "DraftCartDrawer (Zustand)"
    participant CP as "ark-control-plane (TransactionService)"
    participant Store as "Store (IP Reservation Mutex)"
    participant K8s as "K8s DryRunner"
    participant Git as "gitengine (state.git + Lease)"
    participant WD as "Batch Watchdog"

    UI->>CP: ValidateTransaction(STAGED, ops[])
    CP->>CP: TopologicalSortOps + stagedOverlay Pre-flight (<1ms)
    CP->>K8s: Server-Side Dry-Run per op (~15ms)
    CP-->>UI: ValidateTransactionResponse(valid=true, execution_order_ids)
    UI->>CP: CommitTransaction(STAGED, ops[], expected_head_revision_id)
    CP->>Store: ReserveBatchIPs(sorted newClaims, oldRetained)
    CP->>K8s: Re-verify Stage 2 Dry-Run
    CP->>Git: Acquire Lease -> Single Atomic Multi-Dir Commit -> Release Lease
    CP->>Store: Apply ops + Push WatchWorkloads/WatchTopology/WatchActivities
    CP->>WD: StartBatch(batchID, preBatchRevID, members)
    CP-->>UI: CommitTransactionResponse(receipt, activity)
    alt Any member hits FatalError
        WD->>Git: Forward Scoped Commit (prune Creates, restore Updates from preBatchRevID)
        WD->>Store: Release newClaims, retain PriorIPs, emit AUTO_REVERT stream event
    else All members reconcile Running
        WD->>Store: FinalizeBatchReservation (release DualHeldOld IPs)
    end
```

---

### 4.2 P5-3: Spatial Patch-Bay Canvas (`@xyflow/react`) & Live `ovn-trace` Debugger

#### A. 모듈 경계
- `ark-control-plane/pkg/nettrace/tracer.go`: `PacketTracer` 인터페이스 및 공통 보안 규칙 매칭 유틸리티.
- `ark-control-plane/pkg/nettrace/standalone_sim.go`: `standalone` 모드 결정론적 L2/L3/ACL/SNAT 홉 시뮬레이터.
- `ark-control-plane/pkg/nettrace/kubeovn_exec.go`: `kubernetes` 모드 Kube-OVN `ovn-central` 파드 `ovn-trace --minimal` 실행 어댑터 및 홉 파서.
- `ark-control-plane/pkg/server/network_patchbay.go`: `TracePacket` 및 `RewireWorkloadNic` 핸들러 (자동 빈 IP 할당 + `applyTransaction` 위임).
- `ark-web-console/src/components/patchbay/`:
  - `PatchBayCanvas.tsx`: `@xyflow/react` 기반 3계층(VPC Router -> Subnet Switch -> Workload NIC Handle) 결정론적 레이아웃 캔버스.
  - `OvnTraceDebuggerPanel.tsx`: 출발지/목적지 워크로드·프로토콜·포트 선택 및 홉별 경로 하이라이트 인스펙터.

#### B. `standalone` 시뮬레이터 vs `kubernetes` Kube-OVN 어댑터 경계
```go
package nettrace

type PacketTracer interface {
	Trace(ctx context.Context, req *arkv1.TracePacketRequest) (*arkv1.TracePacketResponse, error)
}
```
1. **`StandaloneSimulator` (`--mode=standalone`):**
   - `cache.Store` 스냅샷만 사용하여 `<1ms` 내 결정론적 `TraceHop[]` 생성 (`engine_mode = "standalone-sim"`):
     - `Hop 1 (SOURCE_PORT)`: 출발 워크로드 `source_nic_name` 포트 존재 및 `WORKLOAD_STATUS_RUNNING` 확인.
     - `Hop 2 (LOGICAL_SWITCH)`: 출발 서브넷 L2 스위치 진입 (`node_id = sourceSubnet.Id`).
     - `Hop 3 (ACL / EGRESS)`: 출발 서브넷 `security_rules` 중 `RULE_DIRECTION_EGRESS` 매칭(프로토콜, 포트 범위, 목적지 CIDR). `DENY` 매칭 시 즉시 `TRACE_VERDICT_DROP` 종료.
     - `Hop 4 (LOGICAL_ROUTER / NAT_GATEWAY)`: 동일 서브넷이면 L2 직접 전달로 생략; 타 서브넷이면 동일 `vpc_id` 공유 여부 확인(`vpc-router` 경유, 다른 VPC면 `TRACE_VERDICT_UNREACHABLE`); 외부 공인 IP 목적지면 `subnet.NatOutgoing == true` 확인(`TRACE_VERDICT_REDIRECT_SNAT`, `false`면 `TRACE_VERDICT_DROP`).
     - `Hop 5 (ACL / INGRESS)`: 목적지 서브넷 `RULE_DIRECTION_INGRESS` 보안 규칙 평가.
     - `Hop 6 (DESTINATION_PORT)`: 목적지 워크로드 NIC 도달 (`TRACE_VERDICT_ALLOW`).
2. **`KubeOVNTracer` (`--mode=kubernetes`):**
   - `kube-system` 네임스페이스의 `app=ovn-central` Ready 파드를 조회하고, `client-go/tools/remotecommand`로 **셸을 거치지 않는 순수 인자 배열**(`[]string{"ovn-trace", "--minimal", logicalSwitch, microflowExpr}`)을 5초 타임아웃으로 실행한다(명령어 주입 원천 차단).
   - `microflowExpr` 생성 시 `netip.ParseAddr`와 화이트리스트 프로토콜(`tcp|udp|icmp`), 포트(`1..65535`), Kube-OVN 포트 이름 정규식(`^[a-z0-9.-]+$`) 검증을 선행한다.
   - `ovn-trace` 출력 파이프라인 단계(`ingress(dp="...", inport="...")`, `ct_snat`, `output("...")`, `drop`)를 파싱하여 Ark `TopologyNode.id`(`vpc_id`, `subnet_id`, `workload_id`)로 역매핑된 `TraceHop[]`을 반환한다(`engine_mode = "kube-ovn-trace"`).

#### C. NIC-to-Subnet Rewiring (`RewireWorkloadNic`) 동작
- `@xyflow/react`에서 워크로드의 `eth0` 핸들을 다른 서브넷 노드로 드래그 앤 드롭하면 호출된다.
- `ip_address`가 비어 있으면 서버가 대상 서브넷 CIDR 내 미할당 첫 번째 호스트 IP(`prefix` 순회 + `gateway_ip` 제외 + `Store.HasIP` 미점유 확인)를 결정론적으로 선택해 `allocated_ip`로 채운다.
- `dry_run_only = true` 또는 `mode = TRANSACTION_MODE_STAGED`이면 Git 커밋 없이 갱신된 `WorkloadSpec`을 담은 `staged_operation`과 `ValidateTransactionResponse`만 반환하여 사용자가 즉시 커밋하거나 `DraftCart`에 추가할 수 있게 한다.
- `mode = TRANSACTION_MODE_IMMEDIATE`이면 내부 `applyTransaction` + Dual-Hold IP Reservation을 거쳐 단일 디렉토리 원자적 커밋을 수행하고 `WatchTopology` / `WatchWorkloads` 서버 스트림으로 모든 클라이언트의 캔버스 엣지를 즉시 갱신한다.

#### D. `@xyflow/react` 및 서버 스트림 연동 구조
- `clusterStore.ts`의 `startStreams()`에 `runTopologyStream`(`networkClient.watchTopology({ tenantId, vpcId: "" })`) 및 `runStorageStream`(`storageClient.watchStorage({ tenantId })`)을 추가하여 폴링 없이 토폴로지 그래프(`topology: NetworkTopology | null`)를 실시간 동기화한다.
- `NetworksView.tsx` 상단에 `[Table View | Patch-Bay Canvas]` 세그먼트 스위처를 두어 기존 테이블 뷰(기본값)와 2D 배선 캔버스를 무중단 전환한다.
- 트레이스 실행 시 `TraceHop.node_id`에 해당하는 노드·엣지에 `ALLOW` 경로는 `#8b5cf6` -> `#38bdf8` 애니메이션 스트로크, `DROP` 지점 노드는 `#f43f5e` Rose 보더 배지를 렌더링한다.

---

### 4.3 P5-4: Visual Time-Machine Scrubbing Slider & Cherry-Pick Restore

#### A. 모듈 경계
- `ark-control-plane/pkg/gitengine/cherrypick.go`:
  - `GetRevisionSnapshot` 고도화 (`HEAD` 트리 대비 `UNCHANGED` / `MODIFIED_SINCE` / `DELETED_SINCE` 및 `FieldDelta[]` 산출).
  - `ExtractResourceAtRevision(tenant, revID, kind, name)`: 과거 커밋 트리에서 단일 리소스 매니페스트 추출.
  - `CommitSingleResourceForward`: 현재 `HEAD` 트리 위에서 지정된 단일 리소스 경로(`tenants/<tenant>/<kind>/<name>/manifest.yaml`)만 교체하는 전진 커밋.
- `ark-control-plane/pkg/server/cherrypick_handlers.go`: `SimulateCherryPickRestore`, `ExecuteCherryPickRestore` 핸들러(현재 `HEAD` 및 실시간 `ipLocks` 대비 Stage 1/2 검증 + Dual-Hold 락 + Watchdog 등록).
- `ark-web-console/src/components/AuditHistoryModal.tsx` & `TimeMachineScrubber.tsx`:
  - 모달 상단에 리비전 타임라인 스크러빙 슬라이더(`#rev0 ... #HEAD`) 추가.
  - 슬라이더 이동 시 `activityClient.getRevisionSnapshot`을 호출해 과거 시점 리소스 카드 목록과 현재 `HEAD` 대비 상태 배지(`Modified Since` `#a78bfa`, `Deleted Since` `#f43f5e`, `Unchanged` `#71717a`)를 표시하고 각 리소스 행에 `[Simulate Cherry-Pick]` / `[Restore Resource]` 버튼 제공 (**원시 Git diff, 브랜치명, YAML 파일 경로는 UI에 절대 노출하지 않음**).

#### B. 충돌 안전 단일 리소스 복구 알고리즘 (`CherryPickRestore.tla` 검증 반영)
1. **스냅샷 추출:** `source_revision_id` 커밋에서 `tenants/<tenant>/<kindDir>/<target_name>/manifest.yaml`만 읽는다(없으면 `NotFound`).
2. **현재 `HEAD` 대비 동작 판별:**
   - 현재 `HEAD`에 동일 리소스가 없으면 `restore_action = OPERATION_ACTION_CREATE` (삭제된 리소스 되살리기).
   - 현재 `HEAD`에 동일 리소스가 있고 스펙이 다르면 `restore_action = OPERATION_ACTION_UPDATE` (과거 스펙으로 복원).
   - 현재 `HEAD`와 바이트/정규화 스펙이 완전히 같으면 `NO_DIFF_WITH_HEAD`(`FailedPrecondition`)로 불필요한 빈 커밋을 차단한다.
3. **라이브 상태 대비 Stage 1 + Stage 2 Dry-Run:**
   - 추출된 과거 스펙으로 `TransactionOperation`을 구성하여 현재 `Store` 캐시(활성 서브넷/VPC 존재 여부, 노드 가용 CPU/RAM, 실시간 `ipLocks`) 및 K8s `ServerSideDryRunner`를 통과시킨다.
   - 만약 과거 VM이 쓰던 IP `10.20.1.20`을 현재 다른 실행 중 VM(`vm-cache-01`)이 점유 중이면 `conflict_code = "IP_CONFLICT"`, `safe_dry_run_passed = false`를 즉시 반환한다(`StaleSnapshotConflictRejected`).
4. **원자적 커밋 및 무관 리소스 보호 (`ExecuteCherryPickRestore`):**
   - `expected_head_revision_id`가 지정된 경우 현재 `engine.HeadRevision()`과 대조하여 시뮬레이션 이후 `HEAD`가 변경되었으면 `STALE_HEAD_REVISION`(`Aborted`)으로 재시뮬레이션을 유도한다.
   - `ReserveBatchIPs`로 과거 스펙의 IP를 선점(실행 중 리소스 IP 변경 시 Dual-Hold 유지)하고, `gitengine.Lease` 획득 후 오직 해당 리소스 디렉토리 하나만 갱신하는 전진 커밋(`ACTION_TYPE_CHERRY_PICK_RESTORE`)을 기록한다.
   - 다른 실행 중 VM/네트워크/볼륨 디렉토리는 Git 트리와 `Store` 양쪽에서 1바이트도 변경되지 않는다(`UnrelatedRunningVMUntouched`).

---

### 4.4 P5-5: `Jev` Ghost Blueprint Compiler (Gemini Decision Engine)

#### A. 아키텍처 개요 및 모듈 경계
- `ark-plugins/ai-jev-mcp/pkg/compiler/gemini.go`: Google Gemini REST API (`generateContent`) 클라이언트, `responseSchema` 정의, 응답 파서.
- `ark-plugins/ai-jev-mcp/pkg/compiler/schema_guard.go`: LLM 출력에 대한 엄격한 Go 구조체·도메인 검증기(`ValidateDecisionOutput`) 및 안전 불변식 강제기.
- `ark-plugins/ai-jev-mcp/pkg/compiler/deterministic.go`: `GEMINI_API_KEY` 미설정 또는 네트워크/쿼터 장애 시 동작하는 `TenantContext` 인식 결정론적 폴백 컴파일러.
- `ark-control-plane/pkg/jevbridge/bridge.go`: `cache.Store`에서 시크릿 없는 읽기 전용 `TenantContext`를 추출해 `ai-jev-mcp`의 `/mcp` (`tools/call` -> `compile_intent_to_staged_tx`)를 호출하고 결과를 `TransactionService.CompileIntent` 응답으로 변환하는 내부 브리지.
- `ark-web-console/src/components/QuickJumperModal.tsx`: 기존 `<100ms` 퍼지 점프와 `Jev Ghost Blueprint` 모드를 결합한 하이브리드 커맨드 바.

```mermaid
flowchart LR
    CmdK["Cmd+K Input (QuickJumperModal)"] -->|"CompileIntent(tenant, prompt)"| CP["ark-control-plane (TransactionService)"]
    CP -->|"1. Read <1ms TenantContext"| Cache["cache.Store"]
    CP -->|"2. JSON-RPC POST /mcp"| Jev["ai-jev-mcp (DecisionCompiler)"]
    Jev -->|"GEMINI_API_KEY set"| Gemini["Gemini REST API (gemini-2.5-flash + responseSchema)"]
    Jev -->|"No key / timeout / 5xx"| Fallback["Deterministic Context Compiler"]
    Gemini --> Guard["Go Strict Schema & Safety Guard"]
    Fallback --> Guard
    Guard -->|"mode=STAGED, autoCommit=false"| CP
    CP -->|"3. Force STAGED + Stage 1/2 Dry-Run"| Val["Validator + K8s DryRunner"]
    Val -->|"GhostBlueprintPreview + Validation"| CmdK
    CmdK -->|"User clicks Stage or Confirm"| Cart["DraftCart / CommitTransaction(STAGED)"]
```

#### B. Google Gemini REST API (`generateContent`) 및 `responseSchema` 설계
- **환경 변수 계약 (`ai-jev-mcp` Deployment / Helm Secret):**
  - `GEMINI_API_KEY`: Google AI Studio / Gemini API 키 (HTTP 헤더 `x-goog-api-key`로만 전송; URL 쿼리스트링 및 로그 출력 절대 금지).
  - `GEMINI_MODEL`: 기본값 `gemini-2.5-flash` (운영자 설정으로 `gemini-2.5-pro` 등 교체 가능).
  - `GEMINI_BASE_URL`: 기본값 `https://generativelanguage.googleapis.com` (사내 게이트웨이 및 단위 테스트 `httptest.Server` 주입용).
  - `GEMINI_TIMEOUT_MS`: 기본값 `8000` (`8s` 초과 시 즉시 취소 후 폴백 전환).
- **HTTP 요청 규격:**
  - `POST {GEMINI_BASE_URL}/v1beta/models/{GEMINI_MODEL}:generateContent`
  - Headers: `Content-Type: application/json`, `x-goog-api-key: <REDACTED>`
  - `systemInstruction`: 현재 `TenantContext`(존재하는 VPC/Subnet 이름·CIDR·가용 IP 힌트, StoragePool 목록, 노드 가용 리소스, 기존 워크로드 이름)만 참조하여 인프라 변경 연산 배열을 결정하도록 지시. 프롬프트 인젝션 방어를 위해 사용자 입력은 데이터 블록으로 분리하고 허용된 6종 리소스 외 시스템 권한(`NODE_ROLES`, `PLUGIN`) 생성을 금지.
  - `generationConfig`:
    ```json
    {
      "temperature": 0.1,
      "responseMimeType": "application/json",
      "responseSchema": {
        "type": "OBJECT",
        "required": ["decision_summary", "reasoning_tags", "operations"],
        "properties": {
          "decision_summary": { "type": "STRING" },
          "reasoning_tags": { "type": "ARRAY", "items": { "type": "STRING" } },
          "operations": {
            "type": "ARRAY",
            "items": {
              "type": "OBJECT",
              "required": ["action", "kind", "target_name", "spec"],
              "properties": {
                "action": {
                  "type": "STRING",
                  "enum": ["OPERATION_ACTION_CREATE", "OPERATION_ACTION_UPDATE", "OPERATION_ACTION_DELETE"]
                },
                "kind": {
                  "type": "STRING",
                  "enum": [
                    "RESOURCE_KIND_VIRTUAL_MACHINE",
                    "RESOURCE_KIND_POD",
                    "RESOURCE_KIND_VPC",
                    "RESOURCE_KIND_SUBNET",
                    "RESOURCE_KIND_FLOATING_IP",
                    "RESOURCE_KIND_VOLUME"
                  ]
                },
                "target_name": { "type": "STRING" },
                "spec": {
                  "type": "OBJECT",
                  "properties": {
                    "vcpu": { "type": "INTEGER" },
                    "memory_mib": { "type": "INTEGER" },
                    "image_ref": { "type": "STRING" },
                    "vpc_id": { "type": "STRING" },
                    "cidr_block": { "type": "STRING" },
                    "gateway_ip": { "type": "STRING" },
                    "vlan_id": { "type": "INTEGER" },
                    "mtu": { "type": "INTEGER" },
                    "nat_outgoing": { "type": "BOOLEAN" },
                    "size_gib": { "type": "INTEGER" },
                    "pool_name": { "type": "STRING" },
                    "access_mode": { "type": "STRING" },
                    "workload_id": { "type": "STRING" },
                    "nic_name": { "type": "STRING" },
                    "floating_ip": { "type": "STRING" },
                    "nics": {
                      "type": "ARRAY",
                      "items": {
                        "type": "OBJECT",
                        "required": ["nic_name", "subnet_id"],
                        "properties": {
                          "nic_name": { "type": "STRING" },
                          "subnet_id": { "type": "STRING" },
                          "ip_address": { "type": "STRING" },
                          "vlan_id": { "type": "INTEGER" }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    ```

#### C. 엄격한 Go 검증기 (`ValidateDecisionOutput`) 및 결정론적 폴백
1. **이중 안전 잠금(Double Safety Lock):**
   - **1차 (`ai-jev-mcp` 내부 `ValidateDecisionOutput`):**
     - 연산 개수 `1..16` 제한, DNS-1123 `target_name` 정규식(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$`) 검증, `RESOURCE_KIND_NODE_ROLES` / `RESOURCE_KIND_PLUGIN` 차단, 모든 연산의 `TenantID`를 요청자의 `input.TenantID`로 강제 덮어쓰기(테넌트 탈출 원천 차단), `netip.ParseAddr` / `ParsePrefix` 검증.
     - 출력 봉투에 무조건 `Mode = "TRANSACTION_MODE_STAGED"`, `AutoCommit = false`, `GhostState.StagedOnly = true`, `GhostState.AutoCommit = false`, `GhostState.RequiresConfirmation = true` 강제 설정.
   - **2차 (`ark-control-plane` `CompileIntent` 핸들러):**
     - 플러그인 응답의 `mode`나 `auto_commit` 값을 신뢰하지 않고 서버에서 다시 `TRANSACTION_MODE_STAGED` / `AutoCommit: false` / `RequiresConfirmation: true`로 고정한 뒤, `Validator.ValidateOperations`만 호출한다(`engine.CommitBundle` 및 `Store.ReserveBatchIPs` 호출 경로 자체가 없음).
2. **키 미설정 / 오프라인 결정론적 폴백 경로 (`CompileDeterministicWithContext`):**
   - `GEMINI_API_KEY`가 비어 있거나 Gemini HTTP 호출이 타임아웃/5xx/네트워크 단절로 실패하면 `DecisionEngineSource_DECISION_ENGINE_SOURCE_DETERMINISTIC_FALLBACK`과 사유(`fallback_reason = "GEMINI_API_KEY not configured"` 등)를 기록하고 로컬 결정론적 파서로 즉시 전환한다.
   - 기존 `compiler.go`의 비표준 키(`ghostPreview`, `sourceClause`)를 제거하고 `TenantContext`의 기본 VPC/Subnet/가용 IP/기본 StoragePool을 자동 바인딩해 오프라인 및 CI E2E 환경에서도 Stage 1/2 Dry-Run이 100% 통과하도록 보장한다.

#### D. `Cmd+K` Ghost Blueprint UX 및 안전 불변식
- 사용자가 `Cmd+K` 입력창에 리소스명/IP를 입력하면 기존 `<100ms` 퍼지 점프 리스트가 즉시 표시된다.
- 입력이 `>` 또는 `/jev ` 접두사로 시작하거나 자연어 동사 구문(`create`, `deploy`, `add`, `resize`, `만들어`, `생성` 등)일 때 `[✨ Compile Ghost Blueprint with Jev]` 항목이 활성화되며, `Enter` 입력 시 **절대 커밋하지 않고** `compileGhostIntent`만 호출한다.
- 컴파일 결과가 도착하면 `Cmd+K` 모달 하단에 **Ghost Blueprint Preview 카드**(점선 `#8b5cf6` 보더, 엔진 배지 `GEMINI · gemini-2.5-flash` 또는 `FALLBACK`, 연산별 델타 요약, `Dry-Run Passed` `#38bdf8` / `Conflict` `#f43f5e` 배지)가 렌더링된다.
- 하단 액션 버튼:
  1. `[Stage to Draft Cart]`: Ghost 연산들을 `draftQueue`로 이동하고 Draft Cart 드로어를 연다.
  2. `[Confirm & Commit Staged]`: **`validation.valid === true`일 때만 활성화**되며, 사용자의 명시적 클릭(또는 포커스 후 명시적 확인) 시에만 `CommitTransaction(TRANSACTION_MODE_STAGED)`를 호출한다(`GhostNeverAutoCommits`, `GhostRequiresDryRunAndConfirm`).

---

## 5. TLA+ 정형 명세 및 `everystate@0.4.6` 검증 결과

### 5.1 검증 실행 환경 및 명령
```bash
export PATH=/var/lib/openbot/.config/OpenBot/provider-runtimes/bun/linux-x64/1.4.5/bin:$PATH
cd /var/lib/openbot/OpenBot/Shared/ark-design/tla
bunx everystate@0.4.6 -workers auto StagedTransaction.tla
bunx everystate@0.4.6 -workers auto CherryPickRestore.tla
```

### 5.2 검증 요약표 (최종 복구본 Exit `0`)

| 스펙 파일 | 설정 파일 (`.cfg`) | 모델 상수 | 검증 불변식 | 생성 상태 수 | 고유 상태 수 (Distinct) | 탐색 깊이 (Depth) | 결과 |
| :--- | :--- | :--- | :--- | ---: | ---: | ---: | :---: |
| [StagedTransaction.tla](../specs/tla/StagedTransaction.tla) | [StagedTransaction.cfg](../specs/tla/StagedTransaction.cfg) | `TxIDs={tx1,tx2}`, `Resources={r1,r2}`, `IPs={ip1,ip2}`, `MaxSpec=2`, `MaxRevs=3` | `TypeOK`, `GhostNeverAutoCommits`, `GhostRequiresDryRunAndConfirm`, `NoDoubleIPAllocation`, `GitLeaseExclusiveWriter`, `NoLockLeakOnAbort`, `RunningVMRetainsIPLock`, `UpdateNeverDeletesRunningVM`, `BatchRollbackAtomicity`, `LockReleasedOnTerminalState` | `56,962` | `27,749` | `19` | `exit 0` (`00s`) |
| [CherryPickRestore.tla](../specs/tla/CherryPickRestore.tla) | [CherryPickRestore.cfg](../specs/tla/CherryPickRestore.cfg) | `Resources={r1,r2}`, `IPs={ip1,ip2}`, `Specs={1,2}`, `MaxRevs=5` | `TypeOK`, `UnrelatedRunningVMUntouched`, `NoDoubleIPAllocation`, `StaleSnapshotConflictRejected`, `LockReleasedOnTerminalState` | `417,050` | `196,833` | `10` | `exit 0` (`00s`) |

### 5.3 의도적 불변식/가드 위반 반례(Counterexample) 검증 결과
스펙이 허수아비(vacuous pass)가 아님을 증명하기 위해 각 스펙의 핵심 가드를 의도적으로 제거하여 `everystate`가 정확한 반례(exit `12`)를 포착하는지 확인한 뒤 복구하고 `exit 0`을 재확인했다.

1. **`StagedTransaction.tla` 반례 검증 A — 다중 연산 부분 실패 시 IP 락 누수 (`AbortOnLockOrPreFlightConflict`에서 `txClaimedIPs` 해제 생략):**
   - **결과:** `EXIT_CODE=12` (`Error: Invariant LockReleasedOnTerminalState is violated`, `10,647` states generated, `5,322` distinct, depth `7`).
   - **반례 경로:** `tx1`이 `{r1->ip1, r2->ip2}` 배치 초안 생성 -> 동시 `tx2`가 `r1(ip1)` 선점 -> `tx1`이 `r2(ip2)` 선점 성공 후 `r1(ip1)` 충돌로 중단될 때 `ip2`가 해제되지 않고 영구 누수됨을 포착 -> 가드 복구 후 `exit 0` 확인.
2. **`StagedTransaction.tla` 반례 검증 B — Jev Ghost Dry-Run 게이트 우회 (`ConfirmGhostAndBeginCommit`에서 `ghostDryRunPassed[t] = TRUE` 가드 제거):**
   - **결과:** `EXIT_CODE=12` (`Error: Invariant GhostRequiresDryRunAndConfirm is violated`, `70` states generated, `69` distinct, depth `3`).
   - **반례 경로:** `CompileJevGhostIntent(tx1)` 직후 Dry-Run 검증 없이 `Locking` 단계로 진입하는 경로를 3단계 만에 포착 -> 가드 복구 후 `exit 0` 확인.
3. **`CherryPickRestore.tla` 반례 검증 A — 실행 중 VM IP 변경 시 조기 `oldIP` 해제 레이스 (`FinishCherryPickForwardCommit`에서 커밋 직후 `cpPrevIP` 조기 해제):**
   - **결과:** `EXIT_CODE=12` (`Error: Invariant NoDoubleIPAllocation is violated`, `403,032` states generated, `193,413` distinct, depth `10`).
   - **반례 경로:** `r1(ip1)` 생성(`rev=1`) -> 삭제(`rev=2`) -> `r1(ip2)` 재생성(`rev=3`) -> `rev=1`(`ip1`)로 `r1` 체리픽 커밋(`rev=4`) 직후 `ip2`를 조기 해제 -> `Reconciling` 도중 `r2`가 `ip2`로 생성(`rev=5`) -> `r1` 체리픽 실패 롤백 시 `r1`과 `r2`가 동시에 `ip2`를 점유 -> **Dual-Hold IP Reservation** 적용 후 `417,050` 상태 전수 통과(`exit 0`).
4. **`CherryPickRestore.tla` 반례 검증 B — 단일 디렉토리 전진 복구 대신 전체 스냅샷 트리 덮어쓰기 (`snapPresent[cpSnapRev]` 대입):**
   - **결과:** `EXIT_CODE=12` (`Error: Invariant UnrelatedRunningVMUntouched is violated`, `94,921` states generated, `79,344` distinct, depth `8`).
   - **반례 경로:** `r1` 생성(`rev=1`) -> 무관한 `r2` 생성(`rev=2`) -> `r1` 스펙 변경(`rev=3`) -> `rev=1`에서 `r1` 복원 시 무관하게 실행 중이던 `r2`까지 삭제되는 현상을 포착 -> 단일 리소스 전진 패치(`[snapPresent[rev] EXCEPT ![r] = TRUE]`) 복구 후 `exit 0` 확인.

---

## 6. `everystate conform` JSONL 트레이스 이벤트 스키마

`ark-control-plane/pkg/trace/recorder.go`의 `trace.Observation`(`{"action", "params", "state"}`)을 그대로 사용하며, 아래 두 JSONL 포맷 모두 실제 `bunx everystate@0.4.6 conform` 실행으로 **적합(`exit 0`)** 판정을 확인했다.

> **구현 주의사항:** `everystate conform`에서 TLA+ 함수형 맵 변수(`txOrigin`, `txPhase`, `ipLock`, `liveState` 등)를 `state`에 기록할 때는 모델 상수 도메인 전체 키(`tx1`, `tx2` / `r1`, `r2` / `ip1`, `ip2`)를 빠짐없이 직렬화해야 정확히 매칭된다(기존 `pkg/watchdog/watchdog.go`의 `emitTraceLocked` 패턴과 동일).

### 6.1 `StagedTransaction.tla` 호환 JSONL 트레이스 스키마 (`pkg/watchdog/staged_conform_test.go`)
```json
{"state":{"txPhase":{"tx1":"Idle","tx2":"Idle"},"gitLease":"Free","ipLock":{"ip1":"Free","ip2":"Free"},"clusterState":{"r1":"Absent","r2":"Absent"},"treeRev":0}}
{"action":"CompileJevGhostIntent","params":["tx1",["r1","r2"],{"r1":"Create","r2":"Create"},{"r1":"ip1","r2":"ip2"}],"state":{"txOrigin":{"tx1":"JevGhost","tx2":"None"},"txMode":{"tx1":"STAGED","tx2":"NONE"},"txPhase":{"tx1":"Drafting","tx2":"Idle"},"autoCommit":{"tx1":false,"tx2":false},"ghostDryRunPassed":{"tx1":false,"tx2":false},"ghostConfirmed":{"tx1":false,"tx2":false}}}
{"action":"ValidateGhostBlueprint","params":["tx1"],"state":{"ghostDryRunPassed":{"tx1":true,"tx2":false},"txPhase":{"tx1":"Drafting","tx2":"Idle"}}}
{"action":"ConfirmGhostAndBeginCommit","params":["tx1"],"state":{"ghostConfirmed":{"tx1":true,"tx2":false},"txPhase":{"tx1":"Locking","tx2":"Idle"}}}
{"action":"AcquireNextOpLock","params":["tx1","r1"],"state":{"ipLock":{"ip1":"r1","ip2":"Free"},"txPhase":{"tx1":"Locking","tx2":"Idle"}}}
{"action":"AcquireNextOpLock","params":["tx1","r2"],"state":{"ipLock":{"ip1":"r1","ip2":"r2"},"txPhase":{"tx1":"DryRun","tx2":"Idle"}}}
{"action":"PassDryRunAcquireGitLease","params":["tx1"],"state":{"gitLease":"tx1","txPhase":{"tx1":"Committing","tx2":"Idle"}}}
{"action":"CommitBatchAndReleaseGitLease","params":["tx1"],"state":{"gitLease":"Free","txPhase":{"tx1":"Monitoring","tx2":"Idle"},"clusterState":{"r1":"Provisioning","r2":"Provisioning"},"treeRev":1}}
{"action":"BatchFatalFailureTriggersRevert","params":["tx1"],"state":{"txPhase":{"tx1":"Restoring","tx2":"Idle"}}}
{"action":"CompleteBatchRollback","params":["tx1"],"state":{"txPhase":{"tx1":"Reverted","tx2":"Idle"},"ipLock":{"ip1":"Free","ip2":"Free"},"clusterState":{"r1":"Deleted","r2":"Deleted"},"treeRev":2}}
```

### 6.2 `CherryPickRestore.tla` 호환 JSONL 트레이스 스키마 (`pkg/gitengine/cherrypick_conform_test.go`)
```json
{"state":{"rev":0,"cpPhase":"Idle","gitLease":"Free","ipLock":{"ip1":"Free","ip2":"Free"},"liveState":{"r1":"Absent","r2":"Absent"}}}
{"action":"LiveCreate","params":["r1","ip1",1],"state":{"rev":1,"liveState":{"r1":"Running","r2":"Absent"},"ipLock":{"ip1":"r1","ip2":"Free"}}}
{"action":"LiveCreate","params":["r2","ip2",1],"state":{"rev":2,"liveState":{"r1":"Running","r2":"Running"},"ipLock":{"ip1":"r1","ip2":"r2"}}}
{"action":"LiveUpdateSpec","params":["r1",2],"state":{"rev":3,"liveSpec":{"r1":2,"r2":1}}}
{"action":"ScrubRevisionSnapshot","params":[1,"r1"],"state":{"cpPhase":"Scrubbed","cpSnapRev":1,"cpBaseHead":3,"cpTarget":"r1","cpDesiredIP":"ip1","cpDesiredSpec":1}}
{"action":"SimulateCherryPickPass","state":{"cpPhase":"SimulatedPass","cpBaseHead":3}}
{"action":"BeginCherryPickCommit","state":{"cpPhase":"Committing","gitLease":"CherryPicker","ipLock":{"ip1":"r1","ip2":"r2"}}}
{"action":"FinishCherryPickForwardCommit","state":{"rev":4,"cpCommitRev":4,"cpPhase":"Reconciling","gitLease":"Free","liveState":{"r1":"Running","r2":"Running"},"liveSpec":{"r1":1,"r2":1}}}
{"action":"CherryPickReconcileSucceeds","state":{"cpPhase":"Completed","liveState":{"r1":"Running","r2":"Running"},"liveSpec":{"r1":1,"r2":1},"ipLock":{"ip1":"r1","ip2":"r2"}}}
```

---

## 7. 리스크 점검 (`$pstack-interrogate`) 및 범위 외 항목 (Out of Scope)

### 7.1 핵심 리스크 및 방어책
- **LLM 환각·프롬프트 인젝션 리스크:** Gemini가 허용되지 않은 필드나 타 테넌트 ID, 즉시 커밋 플래그를 출력하더라도 Go `ValidateDecisionOutput`과 `ark-control-plane` 핸들러가 2중으로 `TenantID` 고정, 허용 `ResourceKind` 화이트리스트, `TRANSACTION_MODE_STAGED` 및 `AutoCommit=false`를 강제하고 Stage 1+2 Dry-Run을 통과해야만 커밋 버튼이 열린다.
- **Kube-OVN `ovn-trace` 실행 보안:** 사용자 입력을 셸 문자열에 이어붙이지 않고 `netip.ParseAddr`·정규식 검증 후 `remotecommand` 인자 슬라이스(`execve` 직접 전달) 및 5초 컨텍스트 타임아웃을 강제한다.
- **대규모 히스토리 슬라이더 스크러빙 지연:** `GetRevisionSnapshot`은 인메모리/로컬 bare `state.git` 트리 객체만 직접 순회하므로 워킹트리 체크아웃 비용이 `0`이며, 프론트엔드 슬라이더 드래그 시 `120ms` 디바운스 + `AbortController` 이전 요청 취소로 프레임 드랍을 막는다.

### 7.2 범위 외 항목 (Out of Scope)
- 멀티 테넌트 간 교차 트랜잭션(1개의 `CommitTransaction`은 단일 테넌트 스코프로 제한; 시스템 플러그인/노드 역할 제외).
- `ai-jev-mcp`의 자율 에이전트 루프(클러스터 상태를 스스로 변경하거나 반복 재시도하는 백그라운드 AI 실행은 안전 원칙상 금지; 오직 단발성 Ghost Blueprint 컴파일만 수행).
- UI 내 원시 Git 커밋 그래프/브랜치 병합/YAML 텍스트 에디터 노출 (`HANDOFF.md` Zero Git/YAML in UI 원칙).

---

## 8. 권장 PR 분할 순서 (`1 task = 1 PR` 실행 로드맵)

하위 호환성과 병렬 검증 가능성을 극대화하기 위해 아래 9개 PR 순서로 진행한다.

1. **`PR-1` (`ark-planning`) — Phase 5 설계서 및 TLA+ 정형 스펙 등재:**
   - `specs/tla/StagedTransaction.{tla,cfg}`, `specs/tla/CherryPickRestore.{tla,cfg}` 및 Phase 5 RFC 추가.
   - 게이트: `everystate -workers auto` 전 스펙 `exit 0`.
2. **`PR-2` (`ark-proto`) — Phase 5 하위 호환 Protobuf 계약 확장 (`v0.3.0`):**
   - `common.proto`, `transaction.proto`(`CompileIntent`), `network.proto`(`TracePacket`, `RewireWorkloadNic`), `activity.proto`(`SimulateCherryPickRestore`, `ExecuteCherryPickRestore`, 스냅샷 델타 필드) 추가 및 `gen/go`, `gen/ts` 재생성.
   - 게이트: `buf lint`, `buf breaking --against .git#branch=main`, Go/TS 빌드 통과.
3. **`PR-3` (`ark-control-plane`) — P5-2 Staged Overlay 검증기, 정렬 다중 IP 락(Dual-Hold), 배치 Watchdog:**
   - `pkg/validator/overlay.go`, `pkg/cache/ip_batch.go`, `pkg/watchdog/batch.go`, `applyTransaction` 업그레이드 + `StagedTransaction.tla` 대상 `everystate conform` 통합 테스트.
   - 게이트: `go test ./...`, `everystate conform` `exit 0`, `no-comments` 감사.
4. **`PR-4` (`ark-control-plane`) — P5-3 `PacketTracer` (`StandaloneSimulator` + `KubeOVNTracer`) 및 `RewireWorkloadNic`:**
   - `pkg/nettrace/*` 및 `NetworkService` 신규 RPC 구현 + 단위/통합 테스트.
   - 게이트: `go test ./...`, `no-comments` 감사.
5. **`PR-5` (`ark-control-plane`) — P5-4 `GetRevisionSnapshot` 델타 고도화 및 Cherry-Pick 단일 리소스 복구:**
   - `pkg/gitengine/cherrypick.go`, `ActivityService` 신규 RPC + `CherryPickRestore.tla` 대상 `everystate conform` 통합 테스트.
   - 게이트: `go test ./...`, `everystate conform` `exit 0`, `no-comments` 감사.
6. **`PR-6` (`ark-plugins` + `ark-control-plane`) — P5-5 `ai-jev-mcp` Gemini Decision Engine & Control-Plane Bridge:**
   - `ark-plugins`: `ai-jev-mcp/pkg/compiler/{gemini,schema_guard,deterministic}.go` + Helm chart `GEMINI_API_KEY`/`GEMINI_MODEL` Secret 마운트 + `httptest` 모의 Gemini 서버 테스트.
   - `ark-control-plane`: `pkg/jevbridge` 및 `TransactionService.CompileIntent` 핸들러 연동(또는 레포별 `PR-6a` / `PR-6b` 분리).
   - 게이트: `go test ./...`, 스키마 가드/폴백/안전 불변식 테스트 통과, `no-comments` 감사.
7. **`PR-7` (`ark-web-console`) — P5-2 `TransactionStore` 업그레이드 & `DraftCartDrawer` UI:**
   - 스테이징 장바구니, 드로어 `[Add to Draft Cart]` 연동, 실시간 스트림(`WatchTopology`, `WatchStorage`) 보강.
   - 게이트: `npm run build`, Zero-Green 토큰 검증, Playwright/`e2e --strict-cache` 통과.
8. **`PR-8` (`ark-web-console`) — P5-3 `@xyflow/react` Spatial Patch-Bay 캔버스 & `ovn-trace` 디버거:**
   - `NetworksView` `[Table | Patch-Bay]` 전환, NIC 드래그 재연결, 홉 하이라이트 애니메이션.
   - 게이트: `npm run build`, Playwright/`e2e --strict-cache` 통과.
9. **`PR-9` (`ark-web-console`) — P5-4 Time-Machine 스크러빙 슬라이더 & P5-5 `Cmd+K` Jev Ghost Blueprint UI:**
   - `AuditHistoryModal` 리비전 슬라이더 + 개별 리소스 체리픽 복구 + `QuickJumperModal` Jev Ghost 프리뷰 및 승인 게이트.
   - 게이트: `npm run build`, 전체 E2E 회귀 스위트(`--strict-cache`) 통과.

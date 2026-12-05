# Ark Phase 5 (P5-2 ~ P5-5) 사전 아키텍처 설계 및 TLA+ 정형 검증 명세 (r2 개정판)

- **문서 경로:** `/var/lib/openbot/OpenBot/Shared/ark-design/phase5-design.md`
- **검증 스펙 경로:**
  - `/var/lib/openbot/OpenBot/Shared/ark-design/tla/StagedTransaction.tla` (`.cfg`)
  - `/var/lib/openbot/OpenBot/Shared/ark-design/tla/CherryPickRestore.tla` (`.cfg`)
- **검증된 `everystate conform` 예제 트레이스 경로:**
  - `/var/lib/openbot/OpenBot/Shared/ark-design/tla/traces/staged_example.ndjson` (`20` observations)
  - `/var/lib/openbot/OpenBot/Shared/ark-design/tla/traces/cherrypick_example.ndjson` (`11` observations)
- **대상 레포지토리:** `ark-planning`, `ark-proto`, `ark-control-plane`, `ark-plugins` (`ai-jev-mcp`), `ark-web-console`
- **설계 원칙:** Contract-First (`buf breaking` 무중단 하위 호환), Zero-DB Invisible Bare GitOps (`state.git`), ConnectRPC Server Streaming 전용 (클라이언트 인터벌 폴링 금지), Zero-Green Electric Violet (`DESIGN.md`), `pstack` `no-comments` 규칙, `everystate@0.4.6` 선행 모델 검증 및 `conform` 트레이스 정합성 보장.

---

## 1. 현행 코드베이스 그라운딩 진단 및 r1 교차 리뷰 반영 요약

실제 코드베이스(`ark-proto`, `ark-control-plane`, `ark-web-console`, `ark-plugins`) 전수 분석과 Plumb Review r1(`ark-planning#1`, `ark-proto#1`, `ark-plugins#1`) 지적 사항을 종합해 다음 8가지 안전 계약을 확정했다.

1. **배치 내 상호 참조 검증 및 동일 배치 내 IP 재사용 금지 (`pkg/validator/overlay.go`):**
   - 인메모리 **Staged Overlay Index (`stagedOverlay`)** 및 의존성 위상 정렬(`DELETE` 역순 -> `VPC` -> `SUBNET` -> `VOLUME` -> `VIRTUAL_MACHINE/POD` -> `FLOATING_IP`)로 단일 배치 내 `VPC + Subnet + VM` 생성 교차 참조를 `<1ms`에 검증한다.
   - **동일 배치 내 IP 재사용 명시적 금지 (`BATCH_IP_REUSE_FORBIDDEN`):** 한 배치 안에서 `DELETE` 또는 `UPDATE`로 반납될 예정인 기존 리소스의 IP를 같은 배치의 다른 `CREATE`/`UPDATE` 연산이 할당받는 것은 **엄격히 금지**한다. Flux/KubeVirt 리컨실리에이션이 비동기로 진행되는 동안 삭제·변경 대상 워크로드가 데이터플레인에서 해당 IP를 계속 점유하며, 배치 실패 롤백 시 기존 소유자가 그 IP를 즉시 되찾아야 하기 때문이다. IP 재사용은 반드시 삭제/변경 트랜잭션의 리컨실리에이션이 완료되어 락이 해제된 이후 별도 트랜잭션으로만 허용한다.
2. **`Create` / `Update` (Dual-Hold) / `Delete` (Hold-Until-Deleted) 전체 수명주기 IP 예약 규칙 (`pkg/cache/ip_batch.go`):**
   - `CREATE`: 신규 IP를 사전순(`netip.Addr.Compare`) 원자적 선점(`ReserveBatchIPs`). Stage 2 Dry-Run·Stage 3 Git 커밋 실패 또는 Watchdog 롤백 시 즉시 해제.
   - `UPDATE` (NIC IP 변경 포함): **Dual-Hold IP Reservation** — 리컨실리에이션 완료 전까지 기존 IP(`oldIP`)와 신규 IP(`newIP`) 두 락을 모두 해당 리소스 소유로 유지한다. Watchdog 리컨실리에이션 성공 시 `oldIP` 해제, 실패 롤백 시 `newIP`만 해제하고 `oldIP` 유지.
   - `DELETE`: 커밋 시점에 IP 락을 풀지 않고 `Deleting`(`ACTIVITY_STATUS_RECONCILING`) 상태 동안 기존 `oldIP` 락을 계속 보유한다. Watchdog이 파드/VMI 완전 종료를 확인한 시점(`BatchReconcileSucceeds`)에만 `oldIP`를 해제하며, 동반 배치 연산 실패로 배치 롤백이 일어나면 `oldIP`를 잃지 않고 즉시 `Running`으로 복귀한다.
3. **`expected_head_revision_id` Git Lease 내부 직전 검증 및 하위 호환 규칙 (`pkg/gitengine/engine.go`):**
   - `ExecuteCherryPickRestore`, `ghost_draft_id`가 포함된 모든 Ghost 커밋, 검증된 Staged 장바구니 커밋은 **`expected_head_revision_id` 비어 있음(`""`)을 거부(`INVALID_ARGUMENT: MISSING_EXPECTED_HEAD`)** 한다.
   - 구형 `TRANSACTION_MODE_STAGED` / `TRANSACTION_MODE_IMMEDIATE` 호출자(`expected_head_revision_id == ""` 이고 `ghost_draft_id == ""`)는 호환 경로로 동작하되, 서버가 Stage 1 진입 시점의 `headAtPreFlight = engine.HeadRevision()`을 읽어 내부 `effectiveExpectedHead`로 고정한다.
   - **Lease 내부 원자적 비교 (`RejectStaleHeadUnderLease`):** 모든 쓰기 경로는 `gitengine.Lease.Acquire(ctx)` 획득 직후·커밋 기록 직전에 `currentHead == effectiveExpectedHead`를 다시 검증한다. 중간에 다른 쓰기가 먼저 반영되어 `HEAD`가 달라졌으면 커밋하지 않고 `Lease`와 신규 선점 IP 락을 모두 해제한 뒤 `ABORTED` (`STALE_HEAD_REVISION`)를 반환한다.
4. **커밋 전 실패 정리 및 커밋 직후 크래시 복구 (`AbortGitCommitFailure` & `PostCommitCrashRecover`):**
   - `Lease` 획득 후 Git 오브젝트 기록·참조 갱신 중 I/O 오류나 컨텍스트 취소가 발생하면 `Lease`와 신규 선점 IP(`NewlyLocked`)만 즉시 해제하고 기존 실행 중 리소스의 IP 락과 `state.git` 트리는 그대로 보존한다.
   - `state.git`의 `refs/heads/main` 갱신 시 커밋 트레일러(`Ark-Action-Events`)에 `status = ACTIVITY_STATUS_RECONCILING` 및 `pre_batch_revision_id`를 함께 영속화한다. 커밋 직후 `Watchdog` 메모리 등록 전에 컨트롤 플레인 프로세스가 내려가더라도 재기동 시 HTTP 리스너 오픈 전에 `RecoverPendingReconciliations`가 미종결 `RECONCILING` 커밋을 스캔하여 Dual-Hold / Deleting IP 락과 `Watchdog` 모니터링을 복원한다.
5. **서버 발급 `ghost_draft_id` 바인딩 및 장바구니 편집 시 Dry-Run·승인 무효화 (`pkg/jevbridge/draft_store.go`):**
   - `CompileIntent`는 서버 메모리 `GhostDraftStore`에 `ghost_draft_id -> {tenant_id, actor, operations_digest, head_revision_id, dry_run_passed, confirmed, expires_at, consumed}` 레코드를 발급하고, 미승인 Ghost 다이제스트 집합을 추적한다.
   - 클라이언트가 `ghost_draft_id`를 누락·변조하거나 `ghost_confirmed != true`로 제출하거나, 장바구니에서 연산을 수정(`operations_digest` 불일치)한 채 재검증 없이 커밋을 시도하면 서버가 즉시 거부(`FAILED_PRECONDITION`)한다. 장바구니 편집 시에는 `ValidateTransaction(STAGED, ops, ghost_draft_id)`로 새 다이제스트와 새 `head_revision_id`에 대한 Dry-Run을 다시 통과한 뒤 재승인해야 한다(`GhostEditInvalidatesDryRun`).
6. **전진 전용 리비전 불변성 (`HistoricalSnapshotsImmutable`) 및 경로 한정 롤백:**
   - 모든 정상 커밋과 Watchdog/Cherry-Pick 롤백은 과거 커밋이나 스냅샷을 덮어쓰지 않고 항상 `HEAD` 위에 새 리비전(`rev' = rev + 1`)을 추가하며, 대상 리소스 디렉토리(`tenants/<tenant>/<kind>/<name>/manifest.yaml`)만 갱신하여 무관한 실행 중 워크로드를 100% 보존한다.
7. **NIC Rewire 부분 변경 전제 조건 보존 (`partial_nic_rewire` + `expected_resource_revision_id`):**
   - `RewireWorkloadNic`이 반환하는 스테이징 연산은 `partial_nic_rewire = true`와 `expected_resource_revision_id = workload.Revision.Id`를 기록한다. 장바구니 재검증·커밋 시 대상 워크로드의 리비전이 바뀌었으면 `ABORTED` (`RESOURCE_REVISION_CONFLICT`)로 덮어쓰기를 막고, 일치할 때만 최신 워크로드 스펙의 대상 NIC 하나만 병합한다.
8. **`ai-jev-mcp` 신뢰 경계·리다이렉트 차단·부분 UPDATE 병합:**
   - 컨트롤 플레인 ↔ `ai-jev-mcp` 구간에 내부 공유 Bearer 토큰(`JEV_MCP_SHARED_TOKEN`), K8s `NetworkPolicy`, `64 KiB` 본문 상한, 동시 외부 호출 세마포어를 적용한다.
   - Gemini HTTP 클라이언트는 승인된 HTTPS 오리진만 허용(단위 테스트 루프백 제외)하고 모든 HTTP 리다이렉트를 거부(`http.ErrUseLastResponse`)하여 `x-goog-api-key` 유출을 차단한다.
   - `UPDATE` 연산 컴파일 시 `CREATE` 기본값(기본 이미지/메모리/임의 NIC)을 채우지 않고 `TenantContext`의 기존 리소스 전체 스펙 위에 요청된 변경 필드만 병합하며, 사용자가 명시한 서브넷/리소스 이름을 찾지 못하면 임의 기본값으로 대체하지 않고 명확한 오류를 반환한다.

---

## 2. 영역별 구조 대안 비교 및 결정 근거

### 2.1 후보 아키텍처 기능 비교표

| 비교 항목 | 채택안 (Unified Core Contract + Lease/Draft Guards) | 대안 B (임시 브랜치 / 개별 전용 서비스 분리) | 대안 C (클라이언트 주도 조합 / 브라우저 직접 호출) |
| :--- | :---: | :---: | :---: |
| `buf breaking` 무중단 하위 호환 | ✓ | ✓ | ✓ |
| 기존 7개 코어 서비스 표면 유지 (신규 서비스 증식 억제) | ✓ | — | ✓ |
| 배치 내 VPC+Subnet+VM 교차 참조 `<1ms` 검증 | ✓ | — | — |
| 동일 배치 IP 재사용 차단 + Dual-Hold / Delete 락 보존 | ✓ | — | — |
| Git Lease 내부 `expected_head_revision_id` 원자적 검증 | ✓ | — | — |
| 서버 발급 `ghost_draft_id` 다이제스트·승인 강제 | ✓ | ✓ | — |
| 커밋 후 크래시 재기동 시 미종결 Watchdog·락 복구 | ✓ | — | — |
| 오프라인/에어갭 클러스터 결정론적 폴백 지원 | ✓ | — | — |

### 2.2 기능별 대안 기각 사유
1. **P5-2 (Staged Transaction & IP Lifecycle):**
   - *기각된 대안:* 배치 내 삭제 예정 VM의 IP를 같은 배치의 신규 VM에 즉시 양도하거나 `state.git`에 임시 브랜치를 만드는 방식 -> 비동기 K8s 리컨실리에이션 중 두 파드가 동일 IP로 충돌하거나 롤백 시 기존 VM이 IP를 상실하며, 임시 브랜치는 HA `Lease` 경합과 고아 브랜치를 만든다.
   - *채택안:* 동일 배치 내 IP 재사용을 금지하고 `Create`(선점)·`Update`(Dual-Hold)·`Delete`(종료 확인 후 해제) 규칙과 `Lease` 내부 `expected_head_revision_id` 검증을 결합.
2. **P5-3 (`ovn-trace` & NIC Rewiring):**
   - *기각된 대안:* 프론트엔드가 전체 `WorkloadSpec`을 복사해 일반 `Update` 연산으로 장바구니에 보관 -> 장바구니 대기 중 바뀐 CPU/볼륨 설정을 옛 스펙으로 덮어쓸 위험이 있음.
   - *채택안:* `TransactionOperation`에 `partial_nic_rewire` 및 `expected_resource_revision_id`를 보존해 커밋 직전 리소스 버전 일치 확인 후 해당 NIC만 교체.
3. **P5-4 (Time-Machine & Cherry-Pick Restore):**
   - *기각된 대안:* `git cherry-pick` 패치 적용 또는 `Lease` 획득 전 느슨한 `HEAD` 비교 -> 패치 충돌 및 TOCTOU로 검증 시점과 다른 트리에 복구될 위험.
   - *채택안:* 필수 `expected_head_revision_id`를 `Lease` 내부에서 검증하고 단일 디렉토리 매니페스트만 전진 커밋.
4. **P5-5 (`Jev` Gemini Decision Engine):**
   - *기각된 대안:* `CompileIntent`가 단순 연산 배열만 반환해 일반 `CommitTransaction`과 구분되지 않는 구조 -> 클라이언트가 승인/재검증 없이 커밋 호출 가능.
   - *채택안:* `TransactionService.CompileIntent`가 서버 측 `GhostDraftRecord`(`ghost_draft_id`, `operations_digest`, `head_revision_id`)를 발급·추적하고 `CommitTransaction`이 이를 서버에서 강제 검증.

---

## 3. `ark-proto` 하위 호환 계약 설계 (`buf breaking` 통과 및 무순환 임포트)

`activity.proto` ↔ `transaction.proto` 순환 임포트를 방지하기 위해 `activity.proto`는 `common.proto`만 참조하고 `transaction.proto`가 `activity.proto`를 단방향 임포트한다.

> **Go 서버 핸들러 업그레이드 호환 규칙 (`ark-proto#1` 리뷰 반영):** ConnectRPC 생성 코드는 서비스에 신규 RPC가 추가될 때 Go 서버 핸들러 인터페이스(`NetworkServiceHandler`, `ActivityServiceHandler`, `TransactionServiceHandler`)에 메서드를 추가한다. 기존 `ark-control-plane v0.2.1`은 `ark-proto v0.2.0`에 고정되어 영향을 받지 않으며, `ark-control-plane`에서 `ark-proto` 버전을 올리는 첫 PR에서 `arkv1connect.Unimplemented*Handler` 임베딩(또는 3개 신규 메서드 핸들러 동시 구현)을 함께 포함해 컴파일 단절이 없도록 한다.

### 3.1 `proto/ark/v1/common.proto`
```protobuf
enum ActionType {
  ACTION_TYPE_UNSPECIFIED = 0;
  // ... 기존 1..17 유지 ...
  ACTION_TYPE_MANUAL_ROLLBACK = 17;
  ACTION_TYPE_CHERRY_PICK_RESTORE = 18;
  ACTION_TYPE_REWIRE_NIC = 19;
  ACTION_TYPE_STAGED_BATCH_COMMIT = 20;
}
```

### 3.2 `proto/ark/v1/transaction.proto` (P5-2 & P5-5 `ghost_draft_id` 바인딩 반영)
```protobuf
enum DecisionEngineSource {
  DECISION_ENGINE_SOURCE_UNSPECIFIED = 0;
  DECISION_ENGINE_SOURCE_GEMINI = 1;
  DECISION_ENGINE_SOURCE_DETERMINISTIC_FALLBACK = 2;
}

message TransactionOperation {
  string operation_id = 1;
  OperationAction action = 2;
  ResourceKind kind = 3;
  string tenant_id = 4;
  string target_name = 5;
  google.protobuf.Struct spec = 6;
  string expected_resource_revision_id = 7;
  bool partial_nic_rewire = 8;
}

message ValidateTransactionRequest {
  TransactionMode mode = 1;
  string comment = 2;
  repeated TransactionOperation operations = 3;
  string ghost_draft_id = 4;
}

message ValidateTransactionResponse {
  bool valid = 1;
  ValidationTiming timing = 2;
  repeated OperationValidationResult results = 3;
  repeated string execution_order_ids = 4;
  string head_revision_id = 5;
  string operations_digest = 6;
}

message CommitTransactionRequest {
  TransactionMode mode = 1;
  string comment = 2;
  repeated TransactionOperation operations = 3;
  string expected_head_revision_id = 4;
  string ghost_draft_id = 5;
  bool ghost_confirmed = 6;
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
  string ghost_draft_id = 7;
  string operations_digest = 8;
  string head_revision_id = 9;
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

### 3.3 `proto/ark/v1/network.proto` (P5-3)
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

### 3.4 `proto/ark/v1/activity.proto` (P5-4 무순환 계약)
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
  // ... 기존 6개 RPC 유지 ...
  rpc SimulateCherryPickRestore(SimulateCherryPickRestoreRequest) returns (SimulateCherryPickRestoreResponse);
  rpc ExecuteCherryPickRestore(ExecuteCherryPickRestoreRequest) returns (ExecuteCherryPickRestoreResponse);
}
```

### 3.5 `expected_head_revision_id` 및 `ghost_draft_id` 서버 검증 매트릭스

| 호출 RPC / 경로 | `expected_head_revision_id` | `ghost_draft_id` / `ghost_confirmed` | 서버 동작 및 충돌 응답 |
| :--- | :--- | :--- | :--- |
| `ExecuteCherryPickRestore` | **필수 (`non-empty`)** | 해당 없음 | 누락 시 `INVALID_ARGUMENT`(`MISSING_EXPECTED_HEAD`); `Lease` 내부에서 현재 `HEAD`와 불일치 시 `ABORTED`(`STALE_HEAD_REVISION`) 및 선점 IP 즉시 해제 |
| `CommitTransaction` (Ghost 출처 또는 Ghost 다이제스트 일치) | **필수 (`non-empty`, `record.HeadRevisionID`와 일치)** | **필수 (`ghost_draft_id != ""` & `ghost_confirmed == true`)** | 미승인·ID 누락·연산 다이제스트 변조 시 `FAILED_PRECONDITION`(`GHOST_CONFIRMATION_REQUIRED` / `GHOST_DRAFT_MODIFIED`); `Lease` 내부 `HEAD` 불일치 시 `ABORTED`(`STALE_HEAD_REVISION`) |
| `CommitTransaction` (`STAGED`, UI 장바구니 검증 완료본) | **필수 (`ValidateTransactionResponse.head_revision_id` 전달)** | `ghost_draft_id == ""` | `Lease` 내부에서 현재 `HEAD`와 비교해 중간 쓰기 발생 시 `ABORTED`(`STALE_HEAD_REVISION`) 반환 -> UI가 최신 `HEAD`로 자동 재검증 유도 |
| `CommitTransaction` (구형 `STAGED` / `IMMEDIATE` 호환 호출) | 빈 문자열(`""`) 허용 (하위 호환) | `ghost_draft_id == ""` (단, 미승인 Ghost 다이제스트면 거부) | Stage 1 진입 시점 `headAtPreFlight = HeadRevision()`을 캡처해 `Lease` 내부에서 `currentHead == headAtPreFlight` 검증; 중간 경합 시 `ABORTED`(`STALE_HEAD_REVISION`) |

---

## 4. 기능별 상세 모듈 경계, 핵심 타입 및 데이터 흐름

### 4.1 P5-2: Transactional Draft Cart (`TRANSACTION_MODE_STAGED`)

#### A. 모듈 경계
- `ark-control-plane/pkg/validator/overlay.go`: 배치 연산 위상 정렬(`TopologicalSortOps`), `stagedOverlay` 교차 참조 검증(동일 배치 내 IP 재사용 차단 포함), `partial_nic_rewire` 스펙 병합 및 `expected_resource_revision_id` 확인.
- `ark-control-plane/pkg/cache/ip_batch.go`: 정렬된 다중 IP 원자적 선점(`ReserveBatchIPs`), Dual-Hold 및 Delete 보유(`RetainedPriorIPs`), 실패 정리(`AbortBatchReservation`), 완료 정리(`FinalizeBatchReservation`).
- `ark-control-plane/pkg/gitengine/engine.go`: `CommitBundleExpectedHead(ctx, expectedHead, ...)` — `Lease` 내부에서 `HEAD == expectedHead` 확인 후 원자적 커밋(`status = RECONCILING`, `pre_batch_revision_id` 트레일러 기록).
- `ark-control-plane/pkg/watchdog/batch.go`: 배치 단위 모니터링(`StartBatch`), 경로 한정 전진 롤백(`CompleteBatchRollback`), 프로세스 재기동 시 미종결 `RECONCILING` 커밋 복구(`RecoverPendingReconciliations`).
- `ark-web-console/src/store/transactionStore.ts` & `src/components/DraftCartDrawer.tsx`: 장바구니 상태(`expectedHeadRevisionId`, `ghostDraftId` 보존 및 편집 시 무효화)와 Zero-Green UI.

#### B. 핵심 실행 규칙
1. **배치 위상 정렬 (`TopologicalSortOps`):**
   - `DELETE`: `FLOATING_IP(1) -> VIRTUAL_MACHINE/POD(2) -> VOLUME(3) -> SUBNET(4) -> VPC(5)`
   - `CREATE / UPDATE`: `VPC(6) -> SUBNET(7) -> VOLUME(8) -> VIRTUAL_MACHINE/POD(9) -> FLOATING_IP(10) -> NODE_ROLES/PLUGIN(11)`
   - 동일 우선순위 내에서는 입력 순서를 보존하고 `ValidateTransactionResponse.execution_order_ids` 및 `head_revision_id`를 반환한다.
2. **동일 배치 IP 재사용 금지 + Staged Overlay 검증:**
   - `CREATE VPC` -> `stagedVpcs`, `CREATE SUBNET` -> `stagedSubnets`, `CREATE VOLUME` -> `stagedVolumes`에 등록해 같은 배치 안의 후속 연산이 즉시 참조한다.
   - 배치 안의 `DELETE` 또는 `UPDATE` 대상이 현재 보유 중인 IP(`existingIPsInCluster`)는 **같은 배치 내 다른 리소스의 `CREATE`/`UPDATE`가 절대 사용할 수 없다**(`BATCH_IP_REUSE_FORBIDDEN`). 동일 리소스 자신의 `UPDATE`가 기존 IP를 그대로 유지하는 경우만 허용한다.
3. **IP 예약 획득/해제 및 크래시 복구 시퀀스:**
   - Stage 1: 신규 요구 IP(`NewlyLocked`)를 사전순 정렬해 `Store.ipMu` 아래에서 일괄 검사·선점한다. `UPDATE`(IP 변경)와 `DELETE`의 기존 IP는 `RetainedPriorIPs`로 계속 소유권을 유지한다.
   - Stage 2: K8s `ServerSideDryRunner` 실행. 실패 시 `AbortBatchReservation`이 `NewlyLocked`만 즉시 해제한다.
   - Stage 3: `gitengine.Lease` 획득 -> **`currentHead == effectiveExpectedHead` 확인** (불일치 시 `Lease` + `NewlyLocked` 해제 후 `STALE_HEAD_REVISION` 반환; Git 기록 오류/취소 시에도 동일하게 해제) -> `state.git`에 단일 전진 커밋(`ACTIVITY_STATUS_RECONCILING` + `pre_batch_revision_id`) 기록 -> `Lease` 해제.
   - Stage 4: `Watchdog.StartBatch` 등록. 만약 커밋 직후·Watchdog 등록 전 프로세스가 비정상 종료되면, 재기동 시 `RecoverPendingReconciliations`가 `state.git`의 미종결 `RECONCILING` 커밋과 `pre_batch_revision_id` 트리를 비교해 `NewlyLocked` + `RetainedPriorIPs` 락을 복원하고 `Watchdog` 모니터링을 재개한다.
   - Stage 5: 배치 멤버 전원이 정상 기동되면 `FinalizeBatchReservation`이 `RetainedPriorIPs`(IP 변경 전 구 IP 및 삭제 완료된 워크로드 IP)를 해제하고 `ACTIVITY_STATUS_APPLIED`를 기록한다. 어느 한 멤버라도 치명적 프로비저닝 실패를 겪으면 `CompleteBatchRollback`이 새 전진 리비전(`rev + 1`)을 커밋하여 `CREATE`는 디렉토리 삭제+`NewlyLocked` 해제, `UPDATE`/`DELETE`는 `pre_batch_revision_id`의 단일 리소스 매니페스트 복원+`RetainedPriorIPs` 유지를 원자적으로 수행한다.

#### C. Go 핵심 타입 스케치 (`pstack` `no-comments` 준수)
```go
package cache

type IPClaim struct {
	IP      string
	OwnerID string
}

type BatchReservation struct {
	NewlyLocked      []IPClaim
	RetainedPriorIPs []IPClaim
}

func (s *Store) ReserveBatchIPs(newClaims []IPClaim, retainedPrior []IPClaim) (*BatchReservation, error)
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
	ExpectedHead  string
	PreBatchRevID string
	CommitRevID   string
	Members       []BatchMember
}

func RecoverPendingReconciliations(ctx context.Context, eng *gitengine.Engine, store *cache.Store, wd *Watchdog) error
```

#### D. 프론트엔드 `TransactionStore` 및 Zero-Green Draft Cart UI 계약
```typescript
export interface GhostDraftState {
  ghostDraftId: string;
  operationsDigest: string;
  headRevisionId: string;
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
  activeGhostDraftId: string | null;
  validatedHeadRevisionId: string | null;
  validatedDigest: string | null;
  ghostDraft: GhostDraftState | null;
  validating: boolean;
  committing: boolean;
  compilingIntent: boolean;
  lastValidation: ValidateTransactionResponse | null;
  lastError: string | null;
  addToDraft: (op: TransactionOperation) => void;
  updateDraftOp: (operationId: string, op: TransactionOperation) => void;
  removeFromDraft: (operationId: string) => void;
  clearDraft: () => void;
  validateDraftQueue: (comment?: string) => Promise<ValidateTransactionResponse>;
  commitDraftQueue: (comment: string, ghostConfirmed?: boolean) => Promise<CommitTransactionResponse>;
  compileGhostIntent: (tenantId: string, prompt: string) => Promise<GhostDraftState>;
  promoteGhostToDraftCart: () => void;
  confirmAndCommitGhost: () => Promise<CommitTransactionResponse>;
  discardGhostDraft: () => void;
}
```
- `addToDraft`, `updateDraftOp`, `removeFromDraft` 호출 시 `lastValidation = null`, `validatedHeadRevisionId = null`, `validatedDigest = null`로 즉시 초기화하여 재검증 전 커밋 버튼을 비활성화한다(`GhostEditInvalidatesDryRun`).
- `DraftCartDrawer`는 Zero-Green Electric Violet 토큰(`CREATE` `#38bdf8`, `UPDATE` `#a78bfa`, `DELETE` `#f43f5e`, 배경 `#18181b`, 그림자 없음)만 사용한다.

```mermaid
sequenceDiagram
    participant UI as "DraftCartDrawer / Cmd+K"
    participant CP as "ark-control-plane"
    participant Store as "Store (IP Batch Mutex)"
    participant K8s as "K8s DryRunner"
    participant Git as "gitengine (state.git + Lease)"
    participant WD as "Batch Watchdog"

    UI->>CP: ValidateTransaction(STAGED, ops[], ghost_draft_id?)
    CP->>CP: TopologicalSortOps + NoIntraBatchIPReuse + stagedOverlay (<1ms)
    CP->>K8s: Server-Side Dry-Run (~15ms)
    CP-->>UI: ValidateTransactionResponse(valid=true, head_revision_id=H0, operations_digest=D0)
    UI->>CP: CommitTransaction(STAGED, ops[], expected_head=H0, ghost_draft_id?, ghost_confirmed?)
    CP->>CP: Verify GhostDraftStore(tenant, actor, D0, H0, confirmed)
    CP->>Store: ReserveBatchIPs(sorted NewlyLocked, RetainedPriorIPs)
    CP->>K8s: Re-verify Stage 2 Dry-Run (abort -> free NewlyLocked)
    CP->>Git: Acquire Lease
    alt HEAD != H0 or Git Write Error
        Git-->>CP: STALE_HEAD_REVISION / IO Error -> Release Lease
        CP->>Store: AbortBatchReservation (free NewlyLocked, keep RetainedPriorIPs)
        CP-->>UI: ConnectError(Aborted / Internal)
    else HEAD == H0
        Git->>Git: Append Commit H1 (status=RECONCILING, pre_batch_rev=H0) -> Release Lease
        CP->>Store: Apply status (Provisioning / Running / Deleting) + Stream Push
        opt Crash before StartBatch
            CP->>WD: Startup RecoverPendingReconciliations(H1, H0) restores locks & Watchdog
        end
        CP->>WD: StartBatch(batchID, H0, H1, members)
        CP-->>UI: CommitTransactionResponse(receipt=H1)
        alt All members succeed
            WD->>Store: FinalizeBatchReservation (free Dual-Hold oldIPs & Deleted IPs)
        else Fatal failure on any member
            WD->>Git: Append Forward Scoped Revert H2 (prune Creates, restore Updates/Deletes from H0)
            WD->>Store: Free NewlyLocked, keep RetainedPriorIPs, push AUTO_REVERT
        end
    end
```

---

### 4.2 P5-3: Spatial Patch-Bay Canvas (`@xyflow/react`) & Live `ovn-trace` Debugger

#### A. 모듈 경계
- `ark-control-plane/pkg/nettrace/{tracer,standalone_sim,kubeovn_exec}.go`: `PacketTracer` 인터페이스, `StandaloneSimulator`(`<1ms` 인메모리 L2/L3/ACL/SNAT 평가), `KubeOVNTracer`(`remotecommand` 비-셸 인자 배열 `ovn-trace --minimal` 실행 및 파서).
- `ark-control-plane/pkg/server/network_patchbay.go`: `TracePacket`, `RewireWorkloadNic`.
- `ark-web-console/src/components/patchbay/{PatchBayCanvas,OvnTraceDebuggerPanel}.tsx`: `@xyflow/react` 2D 배선 캔버스 및 `WatchTopology` 서버 스트림 직결.

#### B. `RewireWorkloadNic` 부분 변경 안전 계약 (`partial_nic_rewire`)
- `ip_address == ""` 요청 시 대상 서브넷 CIDR에서 게이트웨이와 `Store.HasIP`(Dual-Hold 및 Deleting 포함) 점유 주소를 제외한 첫 번째 가용 호스트 IP를 결정론적으로 선택한다.
- `dry_run_only = true` 또는 `mode = TRANSACTION_MODE_STAGED`일 때 반환하는 `staged_operation`은 다음 전제 조건을 명시적으로 보존한다:
  - `partial_nic_rewire = true`
  - `expected_resource_revision_id = existingWorkload.Revision.Id`
  - `spec = {"nic_name": nicName, "subnet_id": targetSubnetId, "ip_address": allocatedIp, "vlan_id": targetSubnet.VlanId}`
- 이후 장바구니가 `ValidateTransaction` 또는 `CommitTransaction`을 호출하면 서버는 현재 워크로드의 `Revision.Id`가 `expected_resource_revision_id`와 일치하는지 검사한다. 대기 중 다른 경로로 해당 워크로드가 변경되었다면 `RESOURCE_REVISION_CONFLICT`로 거부하고, 일치할 때만 현재 워크로드 전체 스펙의 해당 NIC 항목 하나만 교체하여 Dual-Hold IP 예약으로 커밋한다.

---

### 4.3 P5-4: Visual Time-Machine Scrubbing Slider & Cherry-Pick Restore

#### A. 모듈 경계
- `ark-control-plane/pkg/gitengine/cherrypick.go`: `GetRevisionSnapshot`(`HEAD` 대비 `UNCHANGED` / `MODIFIED_SINCE` / `DELETED_SINCE` 및 `FieldDelta[]` 산출), `ExtractResourceAtRevision`, `CommitSingleResourceForward` (`Lease` 내부 `expected_head_revision_id` 필수 대조).
- `ark-control-plane/pkg/server/cherrypick_handlers.go`: `SimulateCherryPickRestore`, `ExecuteCherryPickRestore`.
- `ark-web-console/src/components/AuditHistoryModal.tsx`: 리비전 타임라인 슬라이더 및 단일 리소스 체리픽 복원 프리뷰(원시 Git/YAML 노출 제로).

#### B. 충돌 안전 단일 리소스 복원 절차 (`CherryPickRestore.tla` 동기화)
1. `SimulateCherryPickRestore`는 `source_revision_id`에서 대상 리소스 매니페스트만 추출하고 현재 `HEAD`(`head_revision_id`) 및 실시간 `ipLocks` 대비 Stage 1/2 Dry-Run을 수행해 `CherryPickImpact`(`head_revision_id`, `restore_action`, `safe_dry_run_passed`)를 반환한다.
2. `ExecuteCherryPickRestore`는 **`expected_head_revision_id`가 비어 있으면 즉시 `INVALID_ARGUMENT`로 거부**한다.
3. 신규/변경 IP에 대해 `ReserveBatchIPs` 선점(실행 중 리소스의 IP가 바뀌면 기존 IP와 과거 스펙 IP를 **Dual-Hold** 유지) 후 Stage 2 Dry-Run을 재확인한다.
4. `gitengine.Lease` 획득 직후 `currentHead == expected_head_revision_id`를 검사한다:
   - 불일치 시(`RejectStaleHeadUnderLease`) 또는 Git 오류 시(`AbortGitCommitFailure`) 커밋하지 않고 `Lease`와 신규 선점 IP만 해제한다.
   - 일치 시 현재 `HEAD` 트리에서 오직 `tenants/<tenant>/<kindDir>/<target_name>/manifest.yaml` 경로 하나만 교체한 새 리비전(`rev + 1`, `status = RECONCILING`)을 커밋하고 `Lease`를 해제한다.
5. Watchdog 완료 시 Dual-Hold 구 IP를 해제하고, 치명적 실패 시에는 새 리비전(`rev + 2`)을 전진 커밋해 해당 단일 리소스만 직전 상태로 되돌린다(무관한 실행 중 VM은 전 과정에서 무변경).

---

### 4.4 P5-5: `Jev` Ghost Blueprint Compiler (Gemini Decision Engine)

#### A. 모듈 경계 및 보안 경계 (`ark-plugins#1` & `ark-proto#1` 동기화)
- `ark-control-plane/pkg/jevbridge/{bridge,draft_store}.go`:
  - `GhostDraftStore`: 서버 발급 `ghost_draft_id` 레코드(15분 TTL, 최대 1024개 LRU) 및 미승인 Ghost 다이제스트 추적기.
  - 내부 MCP 호출 시 `Authorization: Bearer <JEV_MCP_SHARED_TOKEN>` 헤더 부여 및 `64 KiB` 응답/요청 제한.
- `ark-plugins/ai-jev-mcp/pkg/compiler/{gemini,schema_guard,deterministic,mcp}.go`:
  - `POST /mcp` 인증 미들웨어(`JEV_MCP_SHARED_TOKEN` 상수 시간 비교), 요청 본문 `64 KiB` 상한(`http.MaxBytesReader`), 동시 Gemini 호출 세마포어(기본 `4`), Helm 차트 `NetworkPolicy`(`ark-control-plane` 파드 인그레스만 허용).
  - Gemini 클라이언트는 `GEMINI_BASE_URL`이 승인된 `https://` 오리진인지 검증(테스트용 `127.0.0.1`/`localhost` 예외)하고, `http.Client.CheckRedirect`에서 모든 리다이렉트를 즉시 거부(`http.ErrUseLastResponse`)하여 `x-goog-api-key` 헤더 유출을 원천 차단한다.
  - 기본 모델 환경 변수 `GEMINI_MODEL`을 지원 모델로 설정 가능하며, Gemini 응답 본문의 `modelVersion`을 읽어 실제 실행된 모델명을 `CompileIntentResponse.model_id`에 기록한다.

#### B. 부분 `UPDATE` 스펙 병합 및 명시적 참조 해석 규칙
- **명시적 참조 엄격 해석:** 프롬프트에서 `in subnet blue` / `서브넷 blue에`처럼 참조 리소스를 지정한 경우 목적어(`VM app-01`)와 참조(`subnet blue`)를 분리해 파싱하고 `TenantContext`에서 `blue`의 존재를 확인한다. 지정된 서브넷·VPC·볼륨이 `TenantContext`에 없으면 첫 번째 기본 서브넷으로 조용히 바꾸지 않고 명확한 검증 오류를 반환한다.
- **부분 `UPDATE` 병합(`MergeUpdateWithContext`):** `OPERATION_ACTION_UPDATE` 컴파일 시 `CREATE` 기본값(기본 이미지, 4 GiB RAM, 첫 서브넷 신규 NIC 등)을 절대 주입하지 않는다. `TenantContext`에서 대상 기존 리소스의 전체 스펙을 조회한 뒤 사용자가 요청한 변경 필드(예: `vcpu: 4`)만 덮어쓰고 실제 변경분만 `GhostResourceDiff.deltas`로 산출한다(대상 리소스가 존재하지 않으면 거부).
- **고유 `operation_id` 강제:** LLM이 중복되거나 비어 있는 `operation_id`를 반환하더라도 서버가 결정론적 고유 ID(`jev-op-01..N`)로 정규화하며, 명시된 필드의 타입이나 VLAN 범위(`1..4094`)가 잘못된 경우 임의 기본값으로 뭉개지 않고 스키마 오류 처리한다.

#### C. `ghost_draft_id` 상태 전이 및 승인 강제 흐름
1. `CompileIntent(tenant, prompt)` 성공 시 컨트롤 플레인은 정규화된 연산 배열의 SHA-256 `operations_digest`와 현재 `head_revision_id`를 계산하고 Stage 1/2 `ValidateOperations`를 실행한 뒤 `GhostDraftStore`에 저장한다.
2. 사용자가 `Cmd+K`에서 바로 `[Confirm & Commit Staged]`를 누르면 클라이언트는 `CommitTransaction(mode=STAGED, operations, expected_head_revision_id=H0, ghost_draft_id=ID, ghost_confirmed=true)`를 호출한다. 서버는 `GhostDraftStore`에서 `ID`의 `(tenant, actor, operations_digest, head_revision_id, dry_run_passed == true)` 일치를 확인하고 `ghost_confirmed == true`일 때만 락 획득·커밋으로 진입한다.
3. 사용자가 `[Stage to Draft Cart]`로 장바구니에 옮긴 뒤 연산을 추가·수정·삭제하면 `operations_digest`가 달라져 기존 `dry_run_passed`와 승인이 무효화된다. 장바구니가 `ValidateTransaction(mode=STAGED, operations, ghost_draft_id=ID)`를 호출하면 서버가 새 다이제스트와 현재 `HEAD`로 `GhostDraftRecord`를 갱신(`confirmed = false`, `dry_run_passed = valid`)하며, 이후 사용자가 다시 명시적으로 커밋을 승인해야만 통과된다.

---

## 5. TLA+ 정형 명세 및 `everystate@0.4.6` 재검증 결과

### 5.1 검증 실행 명령
```bash
export PATH=/var/lib/openbot/.config/OpenBot/provider-runtimes/bun/linux-x64/1.4.5/bin:$PATH
cd /var/lib/openbot/OpenBot/Shared/ark-design/tla

bunx everystate@0.4.6 -workers auto StagedTransaction.tla
bunx everystate@0.4.6 -workers auto CherryPickRestore.tla
bunx everystate@0.4.6 conform -config StagedTransaction.cfg -trace traces/staged_example.ndjson StagedTransaction.tla
bunx everystate@0.4.6 conform -config CherryPickRestore.cfg -trace traces/cherrypick_example.ndjson CherryPickRestore.tla
```

### 5.2 검증 요약표 (r2 개정본 전수 `exit 0`)

| 스펙 파일 | 설정 및 예제 트레이스 | 모델 상수 | 검증 불변식 | 생성 상태 수 | 고유 상태 수 (Distinct) | 탐색 깊이 (Depth) | 결과 |
| :--- | :--- | :--- | :--- | ---: | ---: | ---: | :---: |
| [StagedTransaction.tla](file:///var/lib/openbot/OpenBot/Shared/ark-design/tla/StagedTransaction.tla) | [StagedTransaction.cfg](file:///var/lib/openbot/OpenBot/Shared/ark-design/tla/StagedTransaction.cfg) · [staged_example.ndjson](file:///var/lib/openbot/OpenBot/Shared/ark-design/tla/traces/staged_example.ndjson) (`20` obs) | `TxIDs={tx1,tx2}`, `Resources={r1,r2}`, `IPs={ip1,ip2}`, `MaxSpec=2`, `MaxRevs=4` | `TypeOK`, `GhostNeverAutoCommits`, `GhostRequiresDryRunAndConfirm`, `GhostEditInvalidatesDryRun`, `NoDuplicateLiveIP`, `GitLeaseExclusiveWriter`, `NoLockLeakOnAbort`, `ExpectedHeadEnforced`, `HistoricalSnapshotsImmutable`, `UpdateNeverDeletesRunningVM`, `BatchRollbackAtomicity`, `LockReleasedOnTerminalState` | `1,145,434` | `514,837` | `26` | `exit 0` (`03s`, `conform` `exit 0`) |
| [CherryPickRestore.tla](file:///var/lib/openbot/OpenBot/Shared/ark-design/tla/CherryPickRestore.tla) | [CherryPickRestore.cfg](file:///var/lib/openbot/OpenBot/Shared/ark-design/tla/CherryPickRestore.cfg) · [cherrypick_example.ndjson](file:///var/lib/openbot/OpenBot/Shared/ark-design/tla/traces/cherrypick_example.ndjson) (`11` obs) | `Resources={r1,r2}`, `IPs={ip1,ip2}`, `Specs={1,2}`, `MaxRevs=5` | `TypeOK`, `UnrelatedRunningVMUntouched`, `NoDoubleIPAllocation`, `StaleSnapshotConflictRejected`, `HistoricalSnapshotsImmutable`, `LockReleasedOnTerminalState` | `360,506` | `184,065` | `12` | `exit 0` (`00s`, `conform` `exit 0`) |

### 5.3 신규 불변식·가드 의도적 위반 반례(`exit 12`) 확인 결과
격리 사본에서 새로 추가·강화한 8개 가드를 각각 제거하여 `everystate@0.4.6`이 정확히 `EXIT_CODE=12` 반례를 잡아내는지 확인한 후 원복했다.

1. **Staged Stale `HEAD` 허용 (`CommitBatchUnderLease`에서 `treeRev = txExpectedHead[t]` 제거):**
   - `EXIT_CODE=12` — `Invariant ExpectedHeadEnforced is violated` (`212,771` generated / `70,091` distinct / depth `9`).
2. **Cherry-Pick Stale `HEAD` 허용 (`CommitCherryPickUnderLease`에서 `rev = cpBaseHead` 제거):**
   - `EXIT_CODE=12` — `Invariant StaleSnapshotConflictRejected is violated` (`66,980` generated / `40,186` distinct / depth `8`).
3. **Git 커밋 전 실패 시 선점 IP 해제 누락 (`AbortGitCommitFailure`에서 `txClaimedIPs` 해제 생략):**
   - `EXIT_CODE=12` — `Invariant LockReleasedOnTerminalState is violated` (`14,100` generated / `5,289` distinct / depth `5`).
4. **Staged 롤백 시 리비전 미증가/과거 스냅샷 덮어쓰기 (`CompleteBatchRollback`에서 `nextRev == treeRev`):**
   - `EXIT_CODE=12` — `Invariant HistoricalSnapshotsImmutable is violated` (`148,473` generated / `46,278` distinct / depth `8`).
5. **Cherry-Pick 롤백 시 과거 스냅샷 덮어쓰기 (`CherryPickWatchdogRevert`에서 `nextRev == rev`):**
   - `EXIT_CODE=12` — `Invariant HistoricalSnapshotsImmutable is violated` (`153,008` generated / `97,934` distinct / depth `9`).
6. **Ghost 장바구니 편집 후 Dry-Run 유지 (`EditDraftCart`에서 `ghostDryRunPassed = FALSE` 초기화 생략):**
   - `EXIT_CODE=12` — `Invariant GhostEditInvalidatesDryRun is violated` (`828` generated / `514` distinct / depth `4`).
7. **Ghost 미승인 커밋 진입 (`ConfirmGhostAndBeginCommit`에서 `ghostConfirmed = TRUE` 생략):**
   - `EXIT_CODE=12` — `Invariant GhostRequiresDryRunAndConfirm is violated` (`857` generated / `519` distinct / depth `4`).
8. **동일 배치 내 삭제 예정 리소스의 IP 즉시 재사용 허용 (`NoIntraBatchIPReuse` 해제):**
   - `EXIT_CODE=12` — `Invariant NoDuplicateLiveIP is violated` (`287,227` generated / `100,843` distinct / depth `10`).

---

## 6. `everystate conform` JSONL 트레이스 이벤트 스키마

검증된 실제 예제 파일은 [staged_example.ndjson](file:///var/lib/openbot/OpenBot/Shared/ark-design/tla/traces/staged_example.ndjson) (`20`줄: 초기 상태 -> 즉시 생성 -> Ghost 초안 생성 -> Dry-Run -> 장바구니 `[Delete r1, Create r2]` 편집으로 Dry-Run 무효화 -> 재검증 -> 승인 -> Lease 내부 커밋 -> 커밋 직후 크래시 및 `PostCommitCrashRecover` 복구 -> 치명적 실패로 인한 배치 전진 롤백 및 `r1` 복원) 및 [cherrypick_example.ndjson](file:///var/lib/openbot/OpenBot/Shared/ark-design/tla/traces/cherrypick_example.ndjson) (`11`줄: `r1(ip1)` 생성 -> 삭제 -> `r1(ip2)` 재생성 -> `rev=1` 스크러빙 및 시뮬레이션 -> Dual-Hold `ip1+ip2` 선점 및 Lease 내부 커밋 -> 커밋 직후 크래시 및 `PostCommitCrashRecover` 복구 -> 리컨실리에이션 완료 후 구 `ip2` 해제)에 수록되어 있다.

### 6.1 Go 런타임 트레이스 매핑 규칙 (`ark-control-plane/pkg/trace/recorder.go`)
- 첫 번째 줄은 `action` 없이 초기 `state`만 기록하고, 이후 전이마다 `{"action": "<TLA+ Action>", "params": [...], "state": {...}}`를 한 줄씩 기록한다.
- 맵 형태 상태 변수(`txPhase`, `ipLock`, `clusterState`, `liveIP` 등)를 `state`에 포함할 때는 `.cfg`에 선언된 상수 도메인 전체 키(`tx1`, `tx2` / `r1`, `r2` / `ip1`, `ip2`)를 모두 직렬화한다.
- 핵심 전이 매핑:
  - Staged / Ghost 경로: `StageUserCart`, `CompileJevGhostIntent`, `ValidateGhostBlueprint`, `ValidateUserStagedCart`, `EditDraftCart`, `ConfirmGhostAndBeginCommit`, `SubmitValidatedStagedCart`, `SubmitLegacyStagedCart`, `AcquireNextOpLock`, `AbortOnLockOrPreFlightConflict`, `FailStage2DryRun`, `AcquireGitLease`, `RejectStaleHeadUnderLease`, `AbortGitCommitFailure`, `CommitBatchUnderLease`, `RegisterBatchWatchdog`, `PostCommitCrashBeforeWatchdog`, `PostCommitCrashRecover`, `BatchReconcileSucceeds`, `BatchTransientDegraded`, `BatchFatalFailureTriggersRevert`, `CompleteBatchRollback`.
  - Cherry-Pick 경로: `LiveCreate`, `LiveUpdateSpec`, `LiveDelete`, `ScrubRevisionSnapshot`, `SimulateCherryPickPass`, `SimulateCherryPickReject`, `RejectCherryPickPreLeaseConflict`, `AcquireCherryPickLockAndLease`, `RejectStaleHeadUnderLease`, `AbortGitCommitFailure`, `CommitCherryPickUnderLease`, `RegisterCherryPickWatchdog`, `PostCommitCrashBeforeWatchdog`, `PostCommitCrashRecover`, `CherryPickReconcileSucceeds`, `CherryPickWatchdogRevert`.

---

## 7. 리스크 점검 (`$pstack-interrogate`) 및 범위 외 항목 (Out of Scope)

### 7.1 핵심 리스크 및 방어책
- **클라이언트 우회·재전송 리스크:** Ghost 초안을 일반 장바구니 요청처럼 위장해 승인 없이 `CommitTransaction`에 보내더라도 서버 `GhostDraftStore`가 미승인 Ghost 다이제스트를 대조해 차단하며, 1회 커밋된 `ghost_draft_id`는 `Consumed = true`로 재사용이 불가능하다.
- **`ai-jev-mcp` 비용·시크릿 반출 리스크:** 내부 공유 Bearer 토큰 + K8s `NetworkPolicy`로 컨트롤 플레인 외 파드 접근을 차단하고, HTTPS 오리진 검증 및 리다이렉트 전면 거부로 `GEMINI_API_KEY` 외부 유출을 막는다.
- **크래시 윈도우 고아 상태 리스크:** `state.git` 커밋 자체에 `ACTIVITY_STATUS_RECONCILING`과 `pre_batch_revision_id`가 남으므로 별도 외부 DB 없이도 재기동 직후 `RecoverPendingReconciliations`가 Dual-Hold 락과 Watchdog을 결정론적으로 복구한다.

### 7.2 범위 외 항목 (Out of Scope)
- 동일 배치 안에서의 삭제-후-즉시 동일 IP 재할당(별도 후속 트랜잭션으로 분리).
- 멀티 테넌트 교차 트랜잭션 및 자율 반복 실행형 AI 에이전트 루프.
- UI 내 원시 Git diff, 브랜치명, Kubernetes YAML 파일 경로 노출.

---

## 8. 권장 PR 분할 순서 및 필수 CI 게이트 (`1 task = 1 PR`)

1. **`PR-1` (`ark-planning`) — Phase 5 설계서(r2), TLA+ 스펙, 예제 트레이스 및 PR 검증 워크플로 추가:**
   - `docs/PHASE5_DESIGN.md`, `specs/tla/{StagedTransaction,CherryPickRestore}.{tla,cfg}`, `specs/tla/traces/{staged_example,cherrypick_example}.ndjson` 등재.
   - **필수 CI 게이트 (`.github/workflows/verify-tla.yml` on `pull_request` & `push`):** 6개 모델 설정(`GitOpsWatchdog.cfg`, `NodeUpgrade.cfg`, `NodeUpgradeMulti.cfg`, `BootstrapDAG.cfg`, `StagedTransaction.cfg`, `CherryPickRestore.cfg`) 전수 `everystate -workers auto` `exit 0` + 신규 예제 트레이스 2종 `everystate conform` `exit 0`.
2. **`PR-2` (`ark-proto`) — Phase 5 하위 호환 Protobuf 계약 확장 (`ghost_draft_id`·`partial_nic_rewire` 포함):**
   - `common.proto`, `activity.proto`, `transaction.proto`, `network.proto` 및 `gen/go`, `gen/ts` 재생성 + PR CI 워크플로(`buf lint`, `buf breaking`, `go test ./...`, `tsc -p gen/ts/tsconfig.json`, `no-comments`).
3. **`PR-3` (`ark-plugins`) — P5-5 `ai-jev-mcp` Gemini Decision Engine + 보안/병합 가드 + 차트 버전업:**
   - Bearer 토큰 인증, `64 KiB` 제한, 세마포어, HTTPS 전용/리다이렉트 거부, `UPDATE` 기존 스펙 병합, 명시적 참조 검증, 실제 `modelVersion` 기록, 차트/이미지 버전 상향 + PR CI 게이트.
4. **`PR-4` (`ark-control-plane`) — `ark-proto` 바인딩 업그레이드 + P5-2 Staged Overlay·IP Batch(Dual-Hold/Delete)·Lease `expected_head`·크래시 복구 Watchdog:**
   - 신규 3개 RPC 스텁/핸들러 포함 컴파일 무결성 보장 + Go 런타임 `everystate conform` (`StagedTransaction.tla`) 통합 테스트 통과.
5. **`PR-5` (`ark-control-plane`) — P5-3 `PacketTracer` (`StandaloneSimulator` + `KubeOVNTracer`) 및 `RewireWorkloadNic` (`partial_nic_rewire`):**
   - 단위/통합 테스트 및 `no-comments` 감사.
6. **`PR-6` (`ark-control-plane`) — P5-4 `GetRevisionSnapshot` 델타 및 Cherry-Pick 복구 + P5-5 `GhostDraftStore`/`CompileIntent` 브리지:**
   - Go 런타임 `everystate conform` (`CherryPickRestore.tla`) 및 `ghost_draft_id` 변조·미승인·편집 무효화 통합 테스트 통과.
7. **`PR-7` (`ark-web-console`) — P5-2 `TransactionStore` 업그레이드 & Zero-Green `DraftCartDrawer` UI.**
8. **`PR-8` (`ark-web-console`) — P5-3 `@xyflow/react` Spatial Patch-Bay 캔버스 & `ovn-trace` 디버거.**
9. **`PR-9` (`ark-web-console`) — P5-4 Time-Machine 슬라이더 & P5-5 `Cmd+K` Jev Ghost Blueprint UI + 전체 E2E(`--strict-cache`).**

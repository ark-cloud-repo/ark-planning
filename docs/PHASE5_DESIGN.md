# Ark Phase 5 (P5-2 ~ P5-5) 사전 아키텍처 설계 및 TLA+ 정형 검증 명세 (r3 최종 개정판)

- **문서 기준 경로:** `docs/PHASE5_DESIGN.md`
- **검증 스펙 상대 경로:**
  - [StagedTransaction.tla](../specs/tla/StagedTransaction.tla) · [StagedTransaction.cfg](../specs/tla/StagedTransaction.cfg) · [StagedTransactionOverlap3IP.cfg](../specs/tla/StagedTransactionOverlap3IP.cfg) · [StagedTransaction3Tx.cfg](../specs/tla/StagedTransaction3Tx.cfg)
  - [CherryPickRestore.tla](../specs/tla/CherryPickRestore.tla) · [CherryPickRestore.cfg](../specs/tla/CherryPickRestore.cfg) · [CherryPickRestoreOverlap3IP.cfg](../specs/tla/CherryPickRestoreOverlap3IP.cfg)
- **검증된 `everystate conform` 예제 트레이스 상대 경로:**
  - [staged_example.ndjson](../specs/tla/traces/staged_example.ndjson) (`30` observations) · [staged_deferred_release_example.ndjson](../specs/tla/traces/staged_deferred_release_example.ndjson) (`18` observations) · [staged_partial_supersede_restart_example.ndjson](../specs/tla/traces/staged_partial_supersede_restart_example.ndjson) (`23` observations) · [staged_update_delete_reg_inversion_example.ndjson](../specs/tla/traces/staged_update_delete_reg_inversion_example.ndjson) (`14` observations) · [staged_overlap_out_of_order_3ip_example.ndjson](../specs/tla/traces/staged_overlap_out_of_order_3ip_example.ndjson) (`15` observations) · [staged_overlap_3ip_reg_inversion_example.ndjson](../specs/tla/traces/staged_overlap_3ip_reg_inversion_example.ndjson) (`15` observations) · [staged_overlap_3ip_post_settle_restart_example.ndjson](../specs/tla/traces/staged_overlap_3ip_post_settle_restart_example.ndjson) (`15` observations) · [staged_overlap_3ip_rollback_restart_example.ndjson](../specs/tla/traces/staged_overlap_3ip_rollback_restart_example.ndjson) (`16` observations) · [staged_partial_settle_recreate_3tx_example.ndjson](../specs/tla/traces/staged_partial_settle_recreate_3tx_example.ndjson) (`26` observations)
  - [cherrypick_example.ndjson](../specs/tla/traces/cherrypick_example.ndjson) (`15` observations) · [cherrypick_deferred_release_example.ndjson](../specs/tla/traces/cherrypick_deferred_release_example.ndjson) (`9` observations) · [cherrypick_overlap_commit_example.ndjson](../specs/tla/traces/cherrypick_overlap_commit_example.ndjson) (`10` observations) · [cherrypick_overlap_3ip_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_example.ndjson) (`11` observations) · [cherrypick_overlap_3ip_reg_inversion_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_reg_inversion_example.ndjson) (`12` observations) · [cherrypick_overlap_3ip_post_settle_restart_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_post_settle_restart_example.ndjson) (`12` observations) · [cherrypick_overlap_3ip_rollback_restart_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_rollback_restart_example.ndjson) (`13` observations)
- **대상 레포지토리:** `ark-planning`, `ark-proto`, `ark-control-plane`, `ark-plugins` (`ai-jev-mcp`), `ark-web-console`
- **설계 원칙:** Contract-First (`buf breaking` 통과 + 기존 `ark-control-plane` `main` 인터페이스 100% 보존), Zero-DB Invisible Bare GitOps (`state.git`), Git 원하는 상태(Desired)와 클러스터 실행 상태(Live) 분리, ConnectRPC Server Streaming 전용 (클라이언트 인터벌 폴링 금지), Zero-Green Electric Violet (`DESIGN.md`), `pstack` `no-comments` 규칙, `everystate@0.4.6` 선행 모델 검증 및 런타임 RPC `conform` 트레이스 정합성 보장.

---

## 1. 현행 코드베이스 그라운딩 진단 및 r1·r2 전수 리뷰 반영 요약

실제 코드베이스(`ark-proto`, `ark-control-plane`, `ark-web-console`, `ark-plugins`)와 Plumb Review r1·r2(`ark-planning#1`, `ark-proto#1`, `ark-plugins#1`, `ark-control-plane#1`)에서 제기된 모든 설계·정형 검증·통합 경계 이슈를 다음 9가지 잠금 계약으로 확정했다.

1. **Git 원하는 상태(`desiredIP`/`committedSpec`)와 런타임 실행 상태(`liveIP`/`clusterState`) 엄격 분리 및 롤백 가능 구간 내 `prevIP` 영구 보존 (`StagedTransaction.tla` & `pkg/watchdog`):**
   - `CommitTransaction` 및 `ExecuteCherryPickRestore`의 Git 커밋(`CommitBatchUnderLease`)은 `state.git`의 원하는 상태(`committedSpec`, `desiredIP`, `resourceLastRev`, `snapState[nextRev]`, `status = ACTIVITY_STATUS_RECONCILING`, `pre_batch_revision_id`)만 갱신하며, **실행 중인 워크로드의 `liveIP`를 즉시 바꾸거나 구 IP(`prevIP`) 예약을 API 응답 전에 해제하지 않는다.** 인메모리 캐시 삭제 경로와 K8s Informer 파드 삭제 핸들러 역시 소유자의 전체 IP를 일괄 해제하지 않고 배치 컨텍스트(`prevIP` vs 신규 `NewlyLocked`)를 구분해 유지한다.
   - **롤백 가능 구간(`Monitoring` 및 `Degraded`) 내 `prevIP` 절대 미해제:** 일시 장애(`BatchTransientDegraded`)가 치명적 실패(`BatchFatalFailureTriggersRevert`)로 악화되어 전진 롤백될 수 있으므로, `Monitoring`이나 `Degraded` 도중 일부 워크로드의 종료·NIC 전환(`ObserveNicCutoverOrStop`)이 먼저 관측되더라도 **`ipLock[prevIP]`를 절대 미리 풀지 않는다.** 구 IP(`prevIP`) 해제는 오직 배치 전체가 정상 수렴하여 종결되는 `BatchReconcileSucceeds`(`Done`) 시점에만 수행한다(`NoDuplicateLiveIP`, `LockReleasedOnTerminalState`).
   - 운영 `cmd/apiserver`는 K8s/KubeVirt Informer 이벤트를 `BatchWatchdog`(`ObserveNicCutoverOrStop`, `SettleBatchReconcileSucceeded`, `TriggerBatchFatalRollback`)에 직접 연결해 테스트 외부에서도 완료·롤백·주소 반납이 자동 구동되게 한다.
2. **`Degraded -> Fatal Rollback` 전이, `resourceLastRev` 덮어쓰기 방지 가드 및 `RollingBackRuntime` 신규 IP 유지 (`BatchRollbackAtomicity`):**
   - 치명적 실패 전이(`BatchFatalFailureTriggersRevert`)는 `Monitoring`뿐 아니라 `Degraded` 상태에서도 진입 가능하며, `Degraded` 역시 `ActiveRollbackReserves` 리비전 예산을 보유한다.
   - `CompleteBatchRollback`은 `gitengine.Lease` 내부에서 모든 대상 리소스의 최종 커밋 리비전 일치(`\A r \in txTargets[t] : resourceLastRev[r] = txCommitRev[t]`)를 먼저 검증한다. 만약 어느 한 대상이라도 `txCommitRev[t]` 이후 후속 변경으로 분기되었다면 최신 커밋을 덮어쓰지 않고 명시적 복구 상태인 `"RollbackConflict"`로 전이한다.
   - 모든 대상 리비전이 일치하면 새 리비전(`k = rollbackCommitRev[t] = treeRev + 1`)을 전진 커밋하여 `Create`는 `present = FALSE, spec = 0, ip = "None"`으로 제거하고, `Update`/`Delete`는 직전 스펙·IP(`present = TRUE, spec = prevSpec[t][r], ip = prevIP[t][r]`)로 복원하며, 무관한 리소스(`r \notin txTargets[t]`)는 `snapState[k - 1][r]`를 보존한다.
   - 롤백 전 NIC 전환·파드 기동이 아직 관측되지 않았더라도(`liveIP` 미관측), 데이터플레인에서 비동기로 신규 IP가 부착되었을 가능성을 차단하기 위해 **모든 `Create`/`Update` 대상의 신규 선점 IP(`txClaimedIPs[t]`)를 `"RollingBackRuntime"` 진입 시 그대로 잠근 채 유지**하며, 오직 `"RollingBackRuntime"` 단계에서 런타임 종료·분리(`ObserveNicCutoverOrStop`)가 확인된 뒤에야 신규 IP를 해제하고 `"Reverted"`로 종결한다.
3. **동일 배치 내 IP 재사용 금지 (`BATCH_IP_REUSE_FORBIDDEN`):**
   - 한 배치 안에서 `DELETE` 또는 `UPDATE`로 반납될 예정인 기존 리소스의 `liveIP`/`desiredIP`를 같은 배치의 다른 리소스 `CREATE`/`UPDATE`가 할당받는 것을 금지한다.
4. **전체 스펙 다이제스트(`txReqSpec`/`ghostBoundReqSpec`)를 포함한 Ghost 출처·재검증·2단계 소비 및 만료 인덱스 정리 (`GhostConsumedOnlyOnCommit`):**
   - `IntentService.CompileIntent`가 생성하는 모든 연산에는 `source_ghost_draft_id = 9`가 기록되고, 서버 `GhostDraftStore`는 `(ghost_draft_id, actor, tenant_id, operations_digest, head_revision_id, dry_run_passed, expires_at, status)`와 미소비 다이제스트 인덱스를 유지한다. 이때 `operations_digest`는 대상·연산 종류·요청 IP뿐 아니라 **나머지 전체 스펙 페이로드(`txReqSpec` / `ghostBoundReqSpec`)** 를 함께 해싱한다.
   - 따라서 장바구니에서 **동일한 IP를 유지한 채 CPU·메모리·이미지 등 스펙만 수정**하더라도 기존 `dry_run_passed`와 승인이 즉시 무효화되며(`GhostEditInvalidatesDryRun`), `ValidateTransactionRequest.ghost_draft_id = 4` 재검증을 통해 새 `operations_digest`와 `head_revision_id`를 발급받은 뒤 `ghost_confirmed = true`로 승인해야만 커밋할 수 있다.
   - `source_ghost_draft_id`가 붙어 있거나 미소비 Ghost 다이제스트와 일치하는 연산을 일반 `CommitTransaction`(`ghost_draft_id` 누락)으로 우회 제출하거나, 다른 사용자(`actor` 불일치), `IMMEDIATE` 모드, 미승인(`ghost_confirmed = false`), 만료(`Expired`), 재전송(`InFlight`/`Consumed`) 상태로 제출하면 서버가 즉시 거부(`RejectedGhostPolicy`)한다. 또한 재전송 방지 보존 기한이 지난 만료 레코드는 보조 다이제스트 인덱스와 함께 일괄 수거(GC)하여 메모리 누적을 방지한다.
5. **기존 `ark-control-plane` `main` 빌드를 깨지 않는 부가형(Additive) ConnectRPC 서비스 분리:**
   - 기존 `NetworkService`(11개 RPC), `ActivityService`(6개 RPC — `GetRevisionSnapshot` 포함), `TransactionService`(2개 RPC)의 메서드 집합을 `main`(`49e80f7`)과 100% 동일하게 유지한다.
   - Phase 5 신규 RPC는 부가 서비스인 `NetworkDiagnosticsService`(`TracePacket`), `PatchBayService`(`RewireWorkloadNic`), `TimeMachineService`(`SimulateCherryPickRestore`, `ExecuteCherryPickRestore`), `IntentService`(`CompileIntent`)에 배치하여 `ark-proto#1` 단독 병합 시에도 기존 Go 서버 핸들러 인터페이스 컴파일이 절대 깨지지 않게 보장한다.
6. **검증 시작 시점 `HEAD` 캡처 및 `gitengine.Lease` 내부 스펙 병합·리비전 대조:**
   - `ValidateTransaction`, `CompileIntent`, 호환 `CommitTransaction`(`expected_head_revision_id == ""`), 즉시 `RewireWorkloadNic`은 **스토어 상태를 읽기 전**에 `headBeforeRead = engine.HeadRevision()`을 먼저 캡처하고 검증 완료 후에도 `HEAD` 불변을 확인해 도중 변경된 `HEAD`가 이전 검증 결과에 붙지 않게 한다.
   - 모든 쓰기 경로는 `gitengine.Lease` 획득 직후 `currentHead == effectiveExpectedHead`와 대상 리소스 `expected_resource_revision_id` 일치를 재검증하고, **부분 패치(`patch_update` / `partial_nic_rewire`)의 원본 전체 스펙 병합을 `Lease` 내부에서 수행**한다.
7. **`ai-jev-mcp` 패치 전용(`patch_update: true`) `UPDATE` 컴파일 및 본문 읽기 타임아웃:**
   - `ai-jev-mcp`는 `UPDATE` 연산에 대해 `CREATE` 기본값(VPC 기본 CIDR `10.100.0.0/16`, 첫 스토리지 풀, 기본 이미지/메모리/보조 NIC 등)을 절대 주입하지 않고, 프롬프트가 명시한 변경 필드만 담은 패치 스펙(`patch_update = true`, `expected_resource_revision_id` 필수)을 생성한다.
   - `ark-control-plane`이 `Lease` 내부에서 기준 리비전의 정규 전체 매니페스트(`volumes`, `gpu_profile`, 보조 NIC, MAC 주소 포함) 위에 패치를 병합하고 전체 전후 델타(`FieldDelta[]`)를 계산·검증한다.
   - `ai-jev-mcp` HTTP 서버는 `ReadHeaderTimeout(5s)`, `ReadTimeout(10s)`, `WriteTimeout(15s)`, `IdleTimeout(60s)`, `64 KiB` 본문 제한과 함께, 요청 본문을 읽기 전 동시성 세마포어 획득(초과 시 HTTP `429`) 및 요청별 본문 읽기 데드라인(기본 `5s`, 초과 시 HTTP `408`)을 강제해 느린 본문 전송으로 연결을 점유하는 경로를 차단한다.
8. **`WatchTopology` 구독자별 `(tenant_id, vpc_id)` 범위 필터링 및 `KubeOVNTracer` 엄격 판정:**
   - 토폴로지 스트림 브로커는 초기 스냅샷뿐 아니라 이후 모든 이벤트 브로드캐스트마다 각 구독자의 `(tenant_id, vpc_id)` 범위와 권한에 맞게 필터링된 스냅샷을 생성해 전달한다(타 테넌트 유출 및 단일 VPC 이벤트의 전체 캔버스 덮어쓰기 차단).
   - `KubeOVNTracer` 파서는 기본 판정을 `TRACE_VERDICT_UNREACHABLE`로 두고 실제 목적지 논리 포트/업링크 출력이 확인될 때만 `ALLOW`를 반환하며, 앞뒤 단계의 ACL `DROP`/`REJECT`가 중간 `SNAT` 행에 의해 덮어써지지 않게 우선순위를 고정한다.
9. **저장소 상대 경로 링크 및 실운영 RPC 트레이스 `conform` CI 게이트:**
   - 문서 내 모든 스펙·트레이스 링크는 `../specs/tla/...` 상대 경로로 고정하여 GitHub에서 바로 열람 가능하게 하고, `ark-control-plane` 통합 테스트는 별도 모의 구조체가 아닌 실제 RPC 핸들러·Watchdog 실행 경로가 기록한 트레이스를 `everystate@0.4.6 conform`에 통과시킨다.

---

## 2. 영역별 구조 대안 비교 및 결정 근거

### 2.1 후보 아키텍처 기능 비교표

| 비교 항목 | 채택안 (Additive Services + Desired/Live IP Guard + Patch Merge in Lease) | 대안 B (기존 서비스에 RPC 직접 추가 + 커밋 시 즉시 IP 반환) | 대안 C (플러그인 전체 스펙 재조립 + 클라이언트 주도 승인) |
| :--- | :---: | :---: | :---: |
| `buf breaking` 통과 및 `ark-control-plane` `main` 빌드 무중단 | ✓ | — | — |
| 실행 중 워크로드 종료·NIC 전환 관측 전 구 IP 재할당 원천 차단 | ✓ | — | — |
| 배치 롤백 시 전체 대상의 직전 스펙·IP 정확 복원 보장 | ✓ | — | — |
| `Lease` 내부 `HEAD`·리소스 리비전 대조 및 원자적 패치 병합 | ✓ | — | — |
| `UPDATE` 시 기존 볼륨·GPU·보조 NIC·MAC 보존 (`patch_update`) | ✓ | ✓ | — |
| Ghost 출처 추적·재검증·주체/모드 검증·일시 실패 후 재시도 | ✓ | — | — |
| 커밋 직후 크래시 재기동 시 미종결 `RECONCILING` Watchdog 복구 | ✓ | — | — |
| 구독자별 `(tenant_id, vpc_id)` 토폴로지 스트림 격리 | ✓ | — | — |

### 2.2 기능별 대안 기각 사유
1. **서비스 계약 배치 (`ark-proto`):**
   - *기각된 대안:* `NetworkService`, `ActivityService`, `TransactionService`에 신규 RPC를 직접 추가 -> ConnectRPC가 생성하는 Go 서버 인터페이스(`*ServiceHandler`)에 미구현 메서드가 생겨 `ark-control-plane` 기본 브랜치(`main`) 소비자 빌드가 즉시 깨진다.
   - *채택안:* 기존 3개 서비스의 RPC 목록은 `main`과 100% 동일하게 고정(`ActivityService.GetRevisionSnapshot` 포함)하고, 신규 Phase 5 RPC는 `NetworkDiagnosticsService`, `PatchBayService`, `TimeMachineService`, `IntentService` 부가 서비스로 노출한다.
2. **IP 수명주기 및 일시 장애 처리 (`P5-2` & `P5-4`):**
   - *기각된 대안:* Git 커밋 직후 또는 `BatchTransientDegraded` 진입 시점에 `prevIP`를 해제하고 삭제 대상을 `Deleted`로 표시 -> 데이터플레인에서 아직 종료되지 않은 Pod/VMI나 NIC 미전환 워크로드가 점유 중인 IP를 다른 트랜잭션이 중복 예약하게 된다.
   - *채택안:* Git 원하는 상태(`desiredIP`)와 런타임 상태(`liveIP`)를 분리하고 `ObserveNicCutoverOrStop` 관측 전까지 `ipLock`을 유지한다.
3. **`ai-jev-mcp` `UPDATE` 표현 방식 (`P5-5`):**
   - *기각된 대안:* 플러그인이 요약 컨텍스트만으로 전체 워크로드/VPC/볼륨 스펙을 재조립하거나 `CREATE` 기본값을 채움 -> 컨텍스트에 없는 보조 NIC, MAC, 볼륨, GPU 프로필이 유실되거나 의도치 않은 CIDR/스토리지 풀이 주입된다.
   - *채택안:* 플러그인은 명시된 변경 필드만 담은 `patch_update = true` 연산과 `expected_resource_revision_id`만 생성하고, 컨트롤 플레인이 `gitengine.Lease` 내부에서 원본 전체 매니페스트에 병합한다.

---

## 3. `ark-proto` 하위 호환 부가 서비스 계약 설계 (`buf breaking` 및 `main` 빌드 호환)

`activity.proto`는 `common.proto`만 임포트하고 `transaction.proto`가 `activity.proto`를 단방향 임포트하여 순환 참조를 원천 차단한다. 기존 `NetworkService`, `ActivityService`, `TransactionService`의 RPC 시그니처와 개수는 `main`과 동일하게 유지한다.

### 3.1 `proto/ark/v1/common.proto`
```protobuf
enum ActionType {
  ACTION_TYPE_UNSPECIFIED = 0;
  ACTION_TYPE_CREATE_VPC = 1;
  ACTION_TYPE_DELETE_VPC = 2;
  ACTION_TYPE_CREATE_SUBNET = 3;
  ACTION_TYPE_UPDATE_SUBNET = 4;
  ACTION_TYPE_DELETE_SUBNET = 5;
  ACTION_TYPE_ATTACH_FLOATING_IP = 6;
  ACTION_TYPE_RELEASE_FLOATING_IP = 7;
  ACTION_TYPE_CREATE_VOLUME = 8;
  ACTION_TYPE_RESIZE_VOLUME = 9;
  ACTION_TYPE_DELETE_VOLUME = 10;
  ACTION_TYPE_CREATE_SNAPSHOT = 11;
  ACTION_TYPE_CREATE_WORKLOAD = 12;
  ACTION_TYPE_UPDATE_WORKLOAD = 13;
  ACTION_TYPE_DELETE_WORKLOAD = 14;
  ACTION_TYPE_POWER_WORKLOAD = 15;
  ACTION_TYPE_MIGRATE_WORKLOAD = 16;
  ACTION_TYPE_MANUAL_ROLLBACK = 17;
  ACTION_TYPE_CHERRY_PICK_RESTORE = 18;
  ACTION_TYPE_REWIRE_NIC = 19;
  ACTION_TYPE_STAGED_BATCH_COMMIT = 20;
}
```

### 3.2 `proto/ark/v1/transaction.proto` (`TransactionService` 유지 + `IntentService` 부가)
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
  string source_ghost_draft_id = 9;
  bool patch_update = 10;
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
  string ghost_draft_id = 7;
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
}

service IntentService {
  rpc CompileIntent(CompileIntentRequest) returns (CompileIntentResponse);
}
```

### 3.3 `proto/ark/v1/network.proto` (`NetworkService` 11개 RPC 유지 + `NetworkDiagnosticsService`·`PatchBayService` 부가)
```protobuf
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
  rpc ListVpcs(ListVpcsRequest) returns (ListVpcsResponse);
  rpc CreateVpc(CreateVpcRequest) returns (CreateVpcResponse);
  rpc DeleteVpc(DeleteVpcRequest) returns (DeleteVpcResponse);
  rpc ListSubnets(ListSubnetsRequest) returns (ListSubnetsResponse);
  rpc CreateSubnet(CreateSubnetRequest) returns (CreateSubnetResponse);
  rpc UpdateSubnet(UpdateSubnetRequest) returns (UpdateSubnetResponse);
  rpc DeleteSubnet(DeleteSubnetRequest) returns (DeleteSubnetResponse);
  rpc AttachFloatingIp(AttachFloatingIpRequest) returns (AttachFloatingIpResponse);
  rpc ReleaseFloatingIp(ReleaseFloatingIpRequest) returns (ReleaseFloatingIpResponse);
  rpc GetTopology(GetTopologyRequest) returns (GetTopologyResponse);
  rpc WatchTopology(WatchTopologyRequest) returns (stream WatchTopologyResponse);
}

service NetworkDiagnosticsService {
  rpc TracePacket(TracePacketRequest) returns (TracePacketResponse);
}

service PatchBayService {
  rpc RewireWorkloadNic(RewireWorkloadNicRequest) returns (RewireWorkloadNicResponse);
}
```

### 3.4 `proto/ark/v1/activity.proto` (`ActivityService` 6개 RPC 유지 + `TimeMachineService` 부가)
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
  rpc ListActivities(ListActivitiesRequest) returns (ListActivitiesResponse);
  rpc GetActivity(GetActivityRequest) returns (GetActivityResponse);
  rpc SimulateRollback(SimulateRollbackRequest) returns (SimulateRollbackResponse);
  rpc ExecuteRollback(ExecuteRollbackRequest) returns (ExecuteRollbackResponse);
  rpc GetRevisionSnapshot(GetRevisionSnapshotRequest) returns (GetRevisionSnapshotResponse);
  rpc WatchActivities(WatchActivitiesRequest) returns (stream WatchActivitiesResponse);
}

service TimeMachineService {
  rpc SimulateCherryPickRestore(SimulateCherryPickRestoreRequest) returns (SimulateCherryPickRestoreResponse);
  rpc ExecuteCherryPickRestore(ExecuteCherryPickRestoreRequest) returns (ExecuteCherryPickRestoreResponse);
}
```

### 3.5 선행 조건(`expected_head_revision_id`, `expected_resource_revision_id`, `ghost_draft_id`) 강제 계약 매트릭스

| 호출 RPC / 연산 조건 | 필수 선행 조건 필드 | 누락·불일치 시 서버 응답 | `gitengine.Lease` 내부 검증 및 소비 규칙 |
| :--- | :--- | :--- | :--- |
| `TimeMachineService.ExecuteCherryPickRestore` | `expected_head_revision_id` **비어 있음 금지** | 누락 시 `INVALID_ARGUMENT`(`MISSING_EXPECTED_HEAD`); 불일치 시 `ABORTED`(`STALE_HEAD_REVISION`) | `Lease` 내부에서 `currentHead == expected_head_revision_id` 확인 후 단일 경로 전진 커밋(`status = RECONCILING`) |
| `TransactionOperation` (`partial_nic_rewire == true` 또는 `patch_update == true`) | `expected_resource_revision_id` **비어 있음 금지** | 누락 시 `INVALID_ARGUMENT`(`MISSING_EXPECTED_RESOURCE_REVISION`); 버전 불일치 시 `ABORTED`(`RESOURCE_REVISION_CONFLICT`) | `Lease` 내부에서 최신 매니페스트의 `Revision.Id` 일치 재확인 후 원본 전체 스펙 위에 해당 NIC/패치 필드만 병합 |
| `TransactionService.ValidateTransaction` (`ghost_draft_id != ""`) | `mode == STAGED`, `actor == record.actor`, `tenant == record.tenant`, `status == Issued` | 주체 불일치 `PERMISSION_DENIED`; 만료·소비됨 `FAILED_PRECONDITION` | 스토어 조회 **전** 캡처한 `HEAD`가 검증 완료 후에도 동일한지 확인하고 동일 `ghost_draft_id`에 새 `operations_digest`·`head_revision_id` 갱신 |
| `TransactionService.CommitTransaction` (`source_ghost_draft_id != ""`, `ghost_draft_id != ""`, 또는 미소비 Ghost 다이제스트 일치) | `mode == STAGED`, `ghost_draft_id != ""`, `ghost_confirmed == true`, `expected_head_revision_id == record.head_revision_id` (비어 있음 금지), `actor == record.actor` | ID 누락·미승인·다이제스트 불일치·`IMMEDIATE` 모드·만료·중복 시 `FAILED_PRECONDITION` / `PERMISSION_DENIED` | 진입 시 `Issued -> InFlight` 선점; `Lease` 전 실패·Stale `HEAD`·Git I/O 오류 시 `InFlight -> Issued` 복원(재시도 보장); Git 커밋 성공 시에만 `Consumed` 확정 |
| `TransactionService.CommitTransaction` (일반 검증된 `STAGED` 장바구니) | `expected_head_revision_id` **비어 있음 금지**, Ghost 출처·다이제스트 미해당 | `HEAD` 불일치 시 `ABORTED`(`STALE_HEAD_REVISION`) | `Lease` 내부에서 `currentHead == expected_head_revision_id` 확인 후 커밋 |
| `TransactionService.CommitTransaction` / `RewireWorkloadNic` (구형 `expected_head == ""` 호환 또는 `IMMEDIATE`) | Ghost 출처·다이제스트 미해당 (`partial_nic_rewire`/`patch_update`는 `expected_resource_revision_id` 필수) | 중간 쓰기 발생 시 `ABORTED`(`STALE_HEAD_REVISION`) | Stage 1 진입 **전** `headAtEntry = HeadRevision()` 고정 후 `Lease` 내부에서 `currentHead == headAtEntry` 및 대상 리소스 리비전 일치 검증 |

---

## 4. 기능별 상세 모듈 경계, 핵심 타입 및 데이터 흐름

### 4.1 P5-2: Transactional Draft Cart (`TRANSACTION_MODE_STAGED`) & Runtime Watchdog

#### A. 모듈 경계
- `ark-control-plane/pkg/validator/overlay.go`: 위상 정렬(`TopologicalSortOps`), `stagedOverlay` 교차 참조 검증, 동일 배치 IP 재사용 차단(`BATCH_IP_REUSE_FORBIDDEN`), `patch_update` / `partial_nic_rewire` 비어 있지 않은 `expected_resource_revision_id` 검증 및 전체 매니페스트 병합.
- `ark-control-plane/pkg/cache/ip_batch.go`: 사전순 다중 IP 원자적 선점(`ReserveBatchIPs`), Dual-Hold 및 Deleting 보유(`RetainedPriorIPs`), 실패 정리(`AbortBatchReservation`), 리컨실 관측 기반 개별/일괄 반납(`ReleaseObservedPriorIP`, `FinalizeBatchReservation`). 캐시 스토어의 매니페스트 삭제 반영(`ApplyDeletedManifest`)은 IP 예약을 절대 직접 풀지 않는다.
- `ark-control-plane/pkg/gitengine/engine.go`: `CommitBundleExpectedHead` — `Lease` 내부에서 `HEAD` 대조 및 패치 병합 재검증 후 `status = ACTIVITY_STATUS_RECONCILING`, `pre_batch_revision_id` 트레일러와 함께 단일 전진 커밋을 기록한다.
- `ark-control-plane/pkg/watchdog/batch.go`: RPC 핸들러와 직결되는 실런타임 `BatchWatchdog` (`RegisterCommittedBatch`, `ObserveNicCutoverOrStop`, `MarkBatchTransientDegraded`, `CompleteRuntimeBatchRollback`, `SettleBatchReconcileSucceeded`, 재기동 복구 `RecoverPendingBatches`).

#### B. 원하는 상태(Desired) vs 실행 상태(Live) 수명주기 규칙
1. **Stage 0 (검증 시작 `HEAD` 선캡처):** `ValidateTransaction`과 호환 `CommitTransaction`은 스토어를 읽기 전에 `headBeforeRead = engine.HeadRevision()`을 먼저 읽고, Stage 1/2 완료 직후 `engine.HeadRevision() == headBeforeRead`인지 대조한다.
2. **Stage 1 & 2 (IP 선점 및 K8s Server-Side Dry-Run):** 신규 요구 IP(`NewlyLocked`)만 사전순으로 선점하며 기존 `Update`/`Delete` 리소스의 `liveIP`는 `RetainedPriorIPs`로 유지한다. 실패 시 `NewlyLocked`만 즉시 해제하고 Ghost `InFlight` 상태는 `Issued`로 되돌린다.
3. **Stage 3 (`gitengine.Lease` 내부 원자적 검증·병합·커밋):**
   - `Lease` 획득 직후 `currentHead == effectiveExpectedHead`를 확인한다.
   - `patch_update` 또는 `partial_nic_rewire` 연산은 `Lease` 내부에서 `state.git` 최신 매니페스트의 `Revision.Id == expected_resource_revision_id`를 재확인하고 전체 스펙 위에 변경 필드를 병합한다.
   - `state.git`에 `ACTIVITY_STATUS_RECONCILING` 및 `pre_batch_revision_id`가 담긴 커밋 `H1`을 기록한다(Ghost 초안인 경우 이 시점에만 `InFlight -> Consumed` 전환). **이 시점에 `liveIP`와 `RetainedPriorIPs`는 변경·해제되지 않는다.**
4. **Stage 4 (원자적 커밋-Watchdog 예약 인계, 후속 `Update`·`Delete` 추월 커밋 및 역순 Watchdog 등록 시 Git 커밋 순서(`txCommitRev`) 기반 대체 정산):** Git 커밋(`CommitBatchUnderLease`, `txPhase = "CommittedUnwatched"`) 직후 `gitengine.Lease`가 해제되면, 선행 `Update` 배치(`tx1: ip1 -> ip2`)가 아직 `RegisterBatchWatchdog`를 호출하기 전(`"CommittedUnwatched"`)이거나 `Monitoring`/`Degraded`인 동안에도 후행 중첩 `Update` 배치(`tx2: ip2 -> ip3`)뿐 아니라 후속 `Delete` 배치(`tx2: Delete`, 선행 `Create` 미정산 포함)가 `desiredIP[r] \in IPs /\ committedSpec[r] \in Specs /\ clusterState[r] \in {"Running", "Provisioning", "Degraded"}` 조건 아래 락과 `Lease`를 획득해 더 높은 Git 리비전(`txCommitRev[tx2] > txCommitRev[tx1]`)으로 커밋하고 먼저 Watchdog에 등록할 수 있다(고루틴 스케줄링 역전 허용; 단, `Create`는 `~ResourceHasNonSupersededUnsettledTx(r)`를 유지해 미정산 비대체 `Delete`·`Create`와 절대 중첩되지 않되, 다중 리소스 배치에서 다른 멤버가 아직 미정산이더라도 이미 후속 `Delete`로 대체·정산 및 IP 반납이 끝난 멤버의 재생성은 즉시 허용하며 진행 중인 비대체 `Delete`는 정산·롤백 전까지 후속 연산을 차단). 이 인계 창 동안 기존 런타임 Pod/VM 삭제(`ObservePriorPodDeleteDuringHandoff`)나 타 리소스의 동일 IP 선점 시도(`AttemptCompetingIPClaimDuringHandoff`)가 도착하거나 후행 `tx2`(`Update` 또는 `Delete`)가 먼저 수렴(`Done`)·롤백(`Reverted`) 정산되더라도, 아직 인계가 끝나지 않은 `tx1`의 퇴역 보호 토큰(`NonSupersededActiveHoldOnRes`의 `CommittedUnwatched`/`CrashedUnwatched` 보유분)은 유지된다. 뒤늦게 `RegisterBatchWatchdog(tx1)`(또는 크래시 복구 `PostCommitCrashRecover(tx1)`)의 `CompleteWatchdogHandoff`가 실행될 때, 대상 멤버들이 이미 더 최신의 정산 완료 배치(`txPhase[u] \in {"Done", "Reverted"}` 및 `resourceLastRev[r] > txCommitRev[tx1]`)에 의해 대체된 상태라면 등록 순서와 무관하게 Git 커밋 순서(`txCommitRev`)를 기준으로 `tx1`을 즉시 `"Done"`으로 자동 정산하고 비활성 퇴역 IP(`Delete` 정산 후에는 `ip1`·`ip2` 모두, `Delete` 롤백 후에는 `ip1`)를 반납하며(다중 리소스 배치 중 일부 멤버만 대체된 경우 해당 멤버의 퇴역 IP만 반납하고 `"Monitoring"` 진입), 반대로 `tx1`이 먼저 Watchdog에 등록된 뒤 `tx2`(`Delete`)가 정산되면 `BatchReconcileSucceeds(tx2)`가 `ip1`·`ip2`를 동시에 해제해 즉시 재사용 가능하게 한다.
5. **Stage 5 (런타임 Informer 관측 기반 IP 해제 및 `resourceLastRev` 보호 전진 롤백):**
   - `ObserveNicCutoverOrStop`: K8s/KubeVirt Informer가 `Delete` 대상 Pod/VMI 종료 또는 `Create`/`Update` 대상의 신규 IP(`desiredIP`) 부착·전환을 확인하면 런타임 `liveIP`와 `clusterState`를 갱신한다. 단, **`Monitoring` 및 `Degraded` 단계에서는 롤백 가능성이 열려 있으므로 `prevIP`를 절대 해제하지 않는다.**
   - `BatchTransientDegraded` -> `BatchReconcileSucceeds` / `PostSettleRestartRecover` / `BatchFatalFailureTriggersRevert` (대체된 선행 배치 퇴역 IP 승계, 추월 정산 뒤 재기동 복구 및 보류 퇴역 IP 재평가 포함): 일시 장애 시 배치를 `Degraded`로 전환하되 `prevIP`와 `NewlyLocked`를 모두 유지한다. 동일 실행 중 워크로드에 대해 선행 `Update` 배치가 `Monitoring`/`Degraded`인 동안 후행 `Update` 배치가 연속 커밋(`ip1 -> ip2 -> ip3`)되어 후행 배치가 먼저 수렴·정산(`BatchReconcileSucceeds`)될 때, 정산 시점에 현재 `desiredIP`·`liveIP` 및 비대체 활성 보호(`NonSupersededActiveHoldOnRes`)를 전수 재평가해 대체된(superseded) 선행 배치의 퇴역 주소(`ip1`)와 자신의 직전 주소(`ip2`)를 함께 해제한다. 특히 후행 배치가 `Done`으로 정산된 직후 선행 배치의 Git 미결 레코드(`Monitoring`/`Degraded`)가 아직 정리되기 전에 컨트롤 플레인이 재시작(`PostSettleRestartRecover` / `RecoverPendingBatches`)하더라도, 복구 경로가 멤버 단위 대체 여부(`resourceLastRev[r] > txCommitRev[x]` 및 후행 정산 완료 이력)를 재계산·영속화하여 이미 반납된 퇴역 IP(`ip1`, `ip2`)를 절대 다시 예약하지 않고 전 멤버가 대체된 선행 배치를 즉시 `"Done"`으로 자동 정산하며, 다중 리소스 배치(`{r1, r2}`) 중 일부 멤버만 대체된 경우에는 대체된 멤버의 청구분만 제거하고 비대체 멤버(`resourceLastRev[r] = txCommitRev[x]`)의 IP 보호만 정확히 유지한다. 또한 동일 워크로드의 후행 중첩 요청(`AcquireOverlappingPriorIPHold`)이 퇴역 예정 `prevIP`에 임시 보호를 걸고 있는 경우 `deferredReleaseIP`에 보류했다가 후행 요청 중단(`AbortOverlappingPriorIPHold`) 시 재평가하여 즉시 `"Free"`로 반환한다(`LockReleasedOnTerminalState`). 반대로 `Monitoring` 또는 `Degraded`에서 치명적 실패가 확정되면 `BatchFatalFailureTriggersRevert`(`Restoring`)로 진입한다.
   - `CompleteBatchRollback` (`resourceLastRev` 가드 + `RollingBackRuntime` + 중첩 롤백 대체 선행 IP 동시 해제 및 재기동 복구): `gitengine.Lease` 내부에서 `\A r \in txTargets[t] : resourceLastRev[r] = txCommitRev[t]`를 검증해 후속 커밋이 감지되면 덮어쓰지 않고 `"RollbackConflict"`로 전환한다. 일치할 경우 새 리비전(`H2 = rollbackCommitRev[t] = H1 + 1`)을 전진 커밋해 `Create` 제거·`Update`/`Delete` 원본(`prevSpec`, `prevIP`) 복원을 기록하며 `resourceLastRev[r]`를 `H2`로 전진시킨다. 사전 관측 여부와 무관하게 **모든 `Create`/`Update` 신규 할당 IP(`txClaimedIPs[t]`)와 미정산 선행 배치의 퇴역 IP를 잠근 채 `"RollingBackRuntime"`에 진입**하고, 각 워크로드의 실제 종료·복귀(`ObserveNicCutoverOrStop`)가 확인되어 `"Reverted"`로 정산되는 시점에 비대체 활성 보호(`NonSupersededActiveHoldOnRes`·`overlapHoldIP`)가 없는 퇴역·미사용 주소를 전수 재평가한다. 따라서 3-IP 중첩(`tx1: ip1 -> ip2` 미정산 중 `tx2: ip2 -> ip3` 치명적 실패 롤백 복귀 `ip2`) 시나리오에서도 `tx2`가 `"RollingBackRuntime"`에서 `liveIP == ip2` 복귀를 관측해 `"Reverted"`로 정산될 때, 전진 롤백 커밋(`rollbackCommitRev[tx2] > txCommitRev[tx1]`)으로 대체된 `tx1`의 과거 주소(`ip1`)와 `tx2`의 폐기 후보 주소(`ip3`)를 동시에 `"Free"`로 해제하고 복귀 주소(`ip2`)만 유지한다. 또한 `tx2`가 `"Reverted"`로 정산된 직후 `tx1`이 아직 Git상 미결(`Monitoring`/`Degraded`)인 창에서 컨트롤 플레인이 재시작(`PostSettleRestartRecover` / `RecoverPendingBatches`)하더라도, 복구 경로는 후행 정산 판정에서 `"Reverted"`를 `"Done"`과 동일하게 취급(`\E s \in TxIDs : txPhase[s] \in {"Done", "Reverted"}`)하여 `resourceLastRev[r] > txCommitRev[tx1]`로 대체된 `tx1`을 `"Done"`으로 자동 정산하며 이미 해제된 `ip1`·`ip3`를 절대 다시 잠그지 않는다(`prevIP[tx2][r] = ip2` 감사용 보존 유지).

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
func (s *Store) ReleaseObservedPriorIP(ownerID string, oldIP string)
func (s *Store) FinalizeBatchReservation(res *BatchReservation)
```

```go
package server

type GhostDraftStatus string

const (
	GhostDraftIssued   GhostDraftStatus = "Issued"
	GhostDraftInFlight GhostDraftStatus = "InFlight"
	GhostDraftConsumed GhostDraftStatus = "Consumed"
	GhostDraftExpired  GhostDraftStatus = "Expired"
)

type GhostDraftRecord struct {
	ID               string
	TenantID         string
	Actor            string
	OperationsDigest string
	HeadRevisionID   string
	DryRunPassed     bool
	ExpiresAt        time.Time
	Status           GhostDraftStatus
}
```

```mermaid
sequenceDiagram
    participant UI as "DraftCartDrawer / Cmd+K"
    participant CP as "ark-control-plane"
    participant Store as "Store (Desired vs Live IP)"
    participant Git as "gitengine (state.git + Lease)"
    participant WD as "BatchWatchdog + K8s Informer"

    UI->>CP: IntentService.CompileIntent(tenant, prompt)
    CP->>CP: Capture H0 before read + Patch-only UPDATE + Dry-Run
    CP-->>UI: CompileIntentResponse(ghost_draft_id=gd1, digest=D0, head=H0, ops[source_ghost_draft_id=gd1])
    UI->>UI: Edit cart op (invalidates dryRun & confirm, keeps source_ghost_draft_id=gd1)
    UI->>CP: TransactionService.ValidateTransaction(STAGED, editedOps, ghost_draft_id=gd1)
    CP-->>UI: ValidateTransactionResponse(valid=true, ghost_draft_id=gd1, digest=D1, head=H0)
    UI->>CP: TransactionService.CommitTransaction(STAGED, editedOps, expected_head=H0, ghost_draft_id=gd1, ghost_confirmed=true)
    CP->>CP: GhostGate(actor, STAGED, D1, H0) -> status=InFlight
    CP->>Store: ReserveBatchIPs(NewlyLocked, RetainedPriorIPs)
    CP->>Git: Acquire Lease -> Verify HEAD==H0 & Merge patch_update/partial_nic_rewire
    alt Transient Lease/IO Error or Stale HEAD
        Git-->>CP: Error -> Release Lease
        CP->>Store: Free NewlyLocked, keep RetainedPriorIPs, revert gd1 InFlight->Issued
        CP-->>UI: ConnectError (retryable with same gd1)
    else Commit H1 Succeeds
        Git->>Git: Append Commit H1 (status=RECONCILING, pre_batch_rev=H0) -> gd1=Consumed
        CP->>WD: StartBatch(H0, H1, members) (liveIP unchanged, prevIP held)
        CP-->>UI: CommitTransactionResponse(receipt=H1)
        alt All Targets Converge (Monitoring or Degraded)
            WD->>Store: ObserveNicCutoverOrStop (update liveIP, keep prevIP held)
            WD->>Store: BatchReconcileSucceeds -> free prevIP (Done)
        else Fatal Failure from Monitoring or Degraded
            WD->>Git: Acquire Lease -> Check resourceLastRev == H1
            alt Target Diverged After H1
                Git-->>WD: Conflict -> RollbackConflict (preserve newer commit)
            else All Targets Still at H1
                Git->>Git: Append Commit H2 (exact prevSpec/prevIP) -> RollingBackRuntime (keep NewlyLocked held)
                WD->>Store: ObserveNicCutoverOrStop -> confirm stop/detach, free NewlyLocked, keep prevIP (Reverted)
            end
        end
    end
```

#### D. `RollbackConflict` 수동 해소 운영 절차 (`StagedTransaction.tla` 연계)
`CompleteBatchRollback` 수행 시 `gitengine.Lease` 내부에서 대상 리소스 중 하나라도 후속 커밋으로 분기(`resourceLastRev[r] != txCommitRev[t]`)된 경우, 컨트롤 플레인은 후속 변경 덮어쓰기를 차단하기 위해 배치를 `"RollbackConflict"` 상태로 격리하고 보유 중인 대상·IP 락을 유지한다. 운영자는 다음 4단계로 충돌을 수동 종결한다.

1. **분기 리비전 및 대상 식별:** 감사 이력에서 실패 배치 커밋(`txCommitRev`)과 각 대상 리소스의 최신 `HEAD` 리비전(`resourceLastRev`) 차이를 조회해 후속 커밋이 반영된 리소스와 미수렴 실패 리소스를 구분한다.
2. **후속 스펙(`desiredIP`) 대 실제 런타임 IP(`liveIP`) 대조:** `state.git` 최신 `HEAD` 매니페스트의 원하는 주소(`desiredIP`)와 클러스터의 실제 `Pod`/`VirtualMachineInstance` 네트워크 인터페이스(`status.podIPs`, `status.interfaces`) 점유 주소 및 종료 상태를 대조한다.
3. **데이터플레인 수렴 조치:** 실패 배치에서 생성·변경 중이던 잔여 파드/VMI가 여전히 구 스펙이나 폐기 예정 신규 IP를 붙잡고 있으면 해당 워크로드 종료·재조정을 완료하여 런타임 `liveIP`가 최신 `HEAD`의 `desiredIP`와 정확히 일치하도록 만든다.
4. **미사용 IP 락 반환 및 수동 종결:** 어떤 실행·종료 중 워크로드(`liveIP`)도 사용하지 않고 최신 `HEAD` 매니페스트(`desiredIP`)에도 속하지 않는 미사용 예약 IP(`txClaimedIPs` 및 은퇴한 `prevIP`)만 선별 반환한 뒤 배치를 종결 처리한다. 향후 이 수동·관리자 종결 API(`ResolveRollbackConflict`)를 코드로 구현할 때는 반드시 [StagedTransaction.tla](../specs/tla/StagedTransaction.tla)에 해당 전이를 먼저 추가하고 `NoDuplicateLiveIP`·`LockReleasedOnTerminalState`를 `everystate`로 재검증해야 한다.

---

### 4.2 P5-3: Spatial Patch-Bay Canvas (`@xyflow/react`), `WatchTopology` 격리 및 `ovn-trace`

#### A. 모듈 경계
- `ark-control-plane/pkg/nettrace/{tracer,standalone_sim,kubeovn_exec}.go`: `PacketTracer`, `StandaloneSimulator`, `KubeOVNTracer`.
- `ark-control-plane/pkg/server/network_patchbay.go`: `NetworkDiagnosticsServiceHandler` (`TracePacket`), `PatchBayServiceHandler` (`RewireWorkloadNic`).
- `ark-control-plane/pkg/cache/topology_broker.go`: 구독자별 `(tenant_id, vpc_id)` 스코프 필터링 브로커.

#### B. 핵심 안전 규칙
1. **`RewireWorkloadNic` (`PatchBayService`):**
   - 스테이징 응답(`staged_operation`)은 `partial_nic_rewire = true`와 **비어 있지 않은 `expected_resource_revision_id = workload.Revision.Id`** 를 설정한다.
   - 즉시 모드(`TRANSACTION_MODE_IMMEDIATE`) 호출 시에도 스토어 조회 전 `headAtEntry`를 고정하고, `gitengine.Lease` 내부에서 `HEAD`와 `workload.Revision.Id` 일치를 다시 확인한 뒤 대상 NIC 하나만 병합하여 `RECONCILING` + Dual-Hold(`oldIP` + `newIP`)로 커밋하고 `BatchWatchdog`에 등록한다.
2. **`WatchTopology` 구독자별 스코프 격리:**
   - 어떤 테넌트나 단일 VPC 변경 이벤트가 게시되더라도 브로커는 각 활성 구독자의 `(sub.TenantID, sub.VpcID)` 조건으로 노드를 다시 필터링해 전송한다. 타 테넌트 데이터 유출과 단일 VPC 갱신으로 인한 전체 테넌트 토폴로지 덮어쓰기를 모두 차단한다.
3. **`KubeOVNTracer` 보수적 판정:**
   - 초기 판정을 `TRACE_VERDICT_UNREACHABLE`로 시작하며, 이그레스 파이프라인 끝에서 실제 목적지 논리 포트 또는 업링크 `output` 도달이 확인된 경우에만 `TRACE_VERDICT_ALLOW`를 반환한다. 어느 홉에서든 ACL `DROP` 또는 `REJECT`가 발생하면 전후 `ct_snat` 행이 최종 차단 판정을 덮어쓰지 못한다.

---

### 4.3 P5-4: Visual Time-Machine (`TimeMachineService`) & Cherry-Pick Restore

- `TimeMachineService`는 `SimulateCherryPickRestore`, `ExecuteCherryPickRestore`를 제공하고 `GetRevisionSnapshot`은 기존 `ActivityService`(6개 RPC 유지)를 그대로 사용한다.
- `ExecuteCherryPickRestore`는 `expected_head_revision_id`가 비어 있으면 즉시 `INVALID_ARGUMENT`(`MISSING_EXPECTED_HEAD`)로 거부한다.
- **Git 원하는 상태(Desired)와 런타임 실행 상태(Live) 분리 ([CherryPickRestore.tla](../specs/tla/CherryPickRestore.tla) 동기화):**
  1. **전진 복원, 역순 Watchdog 등록(`RegisterPriorSwapWatchdog` vs `RegisterCherryPickWatchdog`) 및 선행 스왑 추월 정산·재기동 복구(`CommitCherryPickUnderLease` -> `ObservePriorPodDeleteDuringCherryPickHandoff` -> `RegisterCherryPickWatchdog` -> `ObserveCherryPickCutover` -> `PostSettleRestartRecover` / `SettleLiveIPSwap`):** 동일 워크로드의 선행 IP 교체 배치(`priorSwapActive = TRUE`)가 이미 Watchdog에 등록된 상태(`priorSwapRegistered = TRUE`)뿐 아니라 아직 커밋 직후 인계 창(`priorSwapRegistered = FALSE`)에 머물러 있더라도, 실 RPC와 동일하게 `gitengine.Lease` 내부에서 `HEAD == expected_head_revision_id`를 검증한 뒤 단일 리소스 경로 전진 커밋(`CommitCherryPickUnderLease`, `status = ACTIVITY_STATUS_RECONCILING`)과 `RegisterCherryPickWatchdog` 선등록을 허용한다. `RegisterPriorSwapWatchdog`가 `RegisterCherryPickWatchdog`보다 나중에 실행되더라도(역순 등록) 정산 이전에 인계가 완료(`priorSwapRegistered = TRUE`)되면 `ObserveCherryPickCutover`가 Git 커밋 순서를 기준으로 `{cpPrevIP, priorSwapOldIP, priorSwapNewIP} \ {cpDesiredIP, "None"}` 전체 퇴역 주소를 즉시 해제하며, 만약 Cherry-Pick이 `priorSwapRegistered = FALSE`인 상태에서 먼저 `Completed`로 정산되더라도 선행 인계 보호분을 유지했다가 뒤늦게 실행되는 `RegisterPriorSwapWatchdog`가 대체 사실을 감지해 `priorSwapActive = FALSE` 자동 정산과 함께 퇴역 주소를 즉시 반납한다. 또한 정산 직후 선행 스왑 미결 레코드(`priorSwapActive = TRUE`, `PriorSwapSupersededBySettledCP = TRUE`)가 남아 있는 창에서 컨트롤 플레인이 재시작(`PostSettleRestartRecover`)하거나 `SettleLiveIPSwap`이 실행되더라도 퇴역 IP(`priorSwapOldIP`, `priorSwapNewIP`)를 절대 재예약하지 않음을 2-IP(`ip1 -> ip2 -> ip1`)와 3-IP(`ip1 -> ip2 -> ip3`) 모두에서 검증한다.
  2. **복원 실패 롤백, 역순 등록·대체 선행 스왑 퇴역 IP 해제 및 재기동 복구(`CherryPickWatchdogRevert` -> `ObserveRollbackCutoverOrStop` -> `RegisterPriorSwapWatchdog` / `PostSettleRestartRecover` / `SettleLiveIPSwap`):** 롤백 Git 커밋(`CherryPickWatchdogRevert`)은 전진 리비전을 기록해 원하는 상태만 직전(`cpPrevIP`)으로 되돌리고, 후보 워크로드가 점유 중일 수 있는 신규 IP(`cpClaimedNewIP`)와 미정산 선행 스왑 주소 잠금을 모두 유지한 채 `RollingBackRuntime`으로 진입한다. 이후 `ObserveRollbackCutoverOrStop`에서 런타임 복귀(`liveIP == restoredIP == cpPrevIP`)가 확인되면 `priorSwapRegistered = TRUE`(정상 등록 및 역순 등록 모두 포함)일 때 `{cpClaimedNewIP, priorSwapOldIP, priorSwapNewIP} \ {restoredIP, "None"}`를 일괄 해제하고 `RolledBack`으로 종결하며, `priorSwapRegistered = FALSE`인 경우에는 `cpClaimedNewIP`만 먼저 해제하고 선행 인계 주소는 뒤따르는 `RegisterPriorSwapWatchdog` 시점에 안전하게 반납한다(`NoDoubleIPAllocation`). 직후 미결 창에서 컨트롤 플레인이 재시작(`PostSettleRestartRecover`)하거나 `SettleLiveIPSwap`이 실행되면 `PriorSwapSupersededBySettledCP`가 `"RolledBack"`을 `"Completed"`와 동일하게 취급(`cpPhase \in {"Completed", "RolledBack"}`)해 `priorSwapActive = FALSE`로 자동 정산하고 퇴역 IP를 절대 재예약하지 않는다. 반대로 Cherry-Pick이 `LeaseHeld`인 동안 등록된 선행 스왑이 먼저 정산(`SettleLiveIPSwap`)되면 `cpDesiredIP = oldIP`일 때 `cpDeferredReleaseIP`로 보류했다가 커밋 중단(`AbortGitCommitFailure`, `RejectStaleHeadUnderLease`) 시 해제하고, 이미 `CommittedUnwatched`/`CrashedUnwatched`/`Reconciling`에 진입한 상태에서 선행 스왑이 정산되면 `cpDesiredIP = oldIP`는 `cpClaimedNewIP`로 승격(`cpDeferredReleaseIP = "None"` 유지)하며 `cpDesiredIP # oldIP`(3-IP)는 `oldIP`를 즉시 해제한다(`LockReleasedOnTerminalState`).

---

### 4.4 P5-5: `Jev` Ghost Blueprint Compiler (`IntentService` & `ai-jev-mcp`)

#### A. 보안 및 타임아웃 경계 (`ark-plugins/ai-jev-mcp`)
- `POST /mcp`는 상수 시간 Bearer 토큰(`JEV_MCP_AUTH_TOKEN`) 검증, 본문 읽기 전 동시성 세마포어(기본 `4`, 초과 시 HTTP `429`), 요청별 `http.ResponseController.SetReadDeadline` 기반 본문 읽기 시간 제한(기본 `5s`, 초과 시 HTTP `408`), `64 KiB` 본문 상한(`http.MaxBytesReader`), HTTP 서버 `ReadHeaderTimeout: 5s`, **`ReadTimeout: 10s`**, `WriteTimeout: 15s`, `IdleTimeout: 60s`, K8s `NetworkPolicy`(`ark-control-plane` 파드 인그레스 전용)를 강제한다.
- Gemini HTTP 클라이언트는 승인된 `https://` 오리진만 허용(단위 테스트 루프백 제외)하고 모든 HTTP 리다이렉트를 거부(`http.ErrUseLastResponse`)한다.

#### B. 패치 전용 `UPDATE` (`patch_update: true`) 및 전체 스펙 병합 규칙
1. **`ai-jev-mcp` 패치 전용 출력:**
   - `OPERATION_ACTION_UPDATE` 컴파일 시 `CREATE` 기본값(VPC `10.100.0.0/16`, 첫 번째 스토리지 풀, 기본 이미지/메모리, 기본 서브넷 NIC 등)을 **절대 채우지 않는다.**
   - 프롬프트에서 변경을 요청한 필드만 `spec`에 담고 `patch_update = true`, `source_ghost_draft_id = draftID`, `expected_resource_revision_id = existing.RevisionID`를 설정한다. `TenantContext`에서 대상 리소스나 `RevisionID`를 찾을 수 없으면 즉시 거부한다.
2. **`ark-control-plane` 정규 전체 매니페스트 병합 및 전체 델타 산출:**
   - 컨트롤 플레인 브리지와 검증기는 스토어 조회 전 `headBeforeRead`를 고정하고, `expected_resource_revision_id`에 해당하는 `state.git` 정규 전체 매니페스트(`volumes`, `gpu_profile`, 보조 NIC 배열, 각 NIC의 `mac_address`, VPC `cidr`, 볼륨 `pool` 포함)를 로드해 요청된 패치 필드만 병합한다.
   - 프리뷰 `GhostResourceDiff.deltas`는 일부 요약 필드가 아니라 병합 전·후 정규 전체 매니페스트 전체 필드를 비교해 계산하므로, 의도치 않은 필드 손실 여부를 100% 드러낸다.
   - 커밋 시에는 `gitengine.Lease` 내부에서 최신 매니페스트의 `Revision.Id == expected_resource_revision_id`를 재검증한 뒤 다시 병합하여 중간 변경 덮어쓰기를 원천 차단한다.

---

## 5. TLA+ 정형 명세 및 `everystate@0.4.6` 최종 검증 결과

### 5.1 검증 실행 명령 (저장소 루트 기준)
```bash
cd specs/tla
bunx everystate@0.4.6 -workers auto -config StagedTransaction.cfg StagedTransaction.tla
bunx everystate@0.4.6 -workers auto -config StagedTransactionOverlap3IP.cfg StagedTransaction.tla
bunx everystate@0.4.6 -workers auto -config StagedTransaction3Tx.cfg StagedTransaction.tla
bunx everystate@0.4.6 -workers auto -config CherryPickRestore.cfg CherryPickRestore.tla
bunx everystate@0.4.6 -workers auto -config CherryPickRestoreOverlap3IP.cfg CherryPickRestore.tla
bunx everystate@0.4.6 conform -config StagedTransaction.cfg -trace traces/staged_example.ndjson StagedTransaction.tla
bunx everystate@0.4.6 conform -config StagedTransaction.cfg -trace traces/staged_deferred_release_example.ndjson StagedTransaction.tla
bunx everystate@0.4.6 conform -config StagedTransaction.cfg -trace traces/staged_partial_supersede_restart_example.ndjson StagedTransaction.tla
bunx everystate@0.4.6 conform -config StagedTransaction.cfg -trace traces/staged_update_delete_reg_inversion_example.ndjson StagedTransaction.tla
bunx everystate@0.4.6 conform -config StagedTransactionOverlap3IP.cfg -trace traces/staged_overlap_out_of_order_3ip_example.ndjson StagedTransaction.tla
bunx everystate@0.4.6 conform -config StagedTransactionOverlap3IP.cfg -trace traces/staged_overlap_3ip_reg_inversion_example.ndjson StagedTransaction.tla
bunx everystate@0.4.6 conform -config StagedTransactionOverlap3IP.cfg -trace traces/staged_overlap_3ip_post_settle_restart_example.ndjson StagedTransaction.tla
bunx everystate@0.4.6 conform -config StagedTransactionOverlap3IP.cfg -trace traces/staged_overlap_3ip_rollback_restart_example.ndjson StagedTransaction.tla
bunx everystate@0.4.6 conform -config StagedTransaction3Tx.cfg -trace traces/staged_partial_settle_recreate_3tx_example.ndjson StagedTransaction.tla
bunx everystate@0.4.6 conform -config CherryPickRestore.cfg -trace traces/cherrypick_example.ndjson CherryPickRestore.tla
bunx everystate@0.4.6 conform -config CherryPickRestore.cfg -trace traces/cherrypick_deferred_release_example.ndjson CherryPickRestore.tla
bunx everystate@0.4.6 conform -config CherryPickRestore.cfg -trace traces/cherrypick_overlap_commit_example.ndjson CherryPickRestore.tla
bunx everystate@0.4.6 conform -config CherryPickRestoreOverlap3IP.cfg -trace traces/cherrypick_overlap_3ip_example.ndjson CherryPickRestore.tla
bunx everystate@0.4.6 conform -config CherryPickRestoreOverlap3IP.cfg -trace traces/cherrypick_overlap_3ip_reg_inversion_example.ndjson CherryPickRestore.tla
bunx everystate@0.4.6 conform -config CherryPickRestoreOverlap3IP.cfg -trace traces/cherrypick_overlap_3ip_post_settle_restart_example.ndjson CherryPickRestore.tla
bunx everystate@0.4.6 conform -config CherryPickRestoreOverlap3IP.cfg -trace traces/cherrypick_overlap_3ip_rollback_restart_example.ndjson CherryPickRestore.tla
```

### 5.2 모델 검증 요약표 (전수 `exit 0`)

| 스펙 파일 | 설정 및 예제 트레이스 | 모델 상수 | 검증 불변식 | 생성 상태 수 | 고유 상태 수 (Distinct) | 탐색 깊이 (Depth) | 결과 |
| :--- | :--- | :--- | :--- | ---: | ---: | ---: | :---: |
| [StagedTransaction.tla](../specs/tla/StagedTransaction.tla) | [StagedTransaction.cfg](../specs/tla/StagedTransaction.cfg) · [staged_example.ndjson](../specs/tla/traces/staged_example.ndjson) (`30` obs) · [staged_deferred_release_example.ndjson](../specs/tla/traces/staged_deferred_release_example.ndjson) (`18` obs) · [staged_partial_supersede_restart_example.ndjson](../specs/tla/traces/staged_partial_supersede_restart_example.ndjson) (`23` obs) · [staged_update_delete_reg_inversion_example.ndjson](../specs/tla/traces/staged_update_delete_reg_inversion_example.ndjson) (`14` obs) | `TxIDs={tx1,tx2}`, `Resources={r1,r2}`, `IPs={ip1,ip2}`, `MaxSpec=2` (`Specs={1,2}`), `MaxRevs=4` | `TypeOK`, `GhostNeverAutoCommits`, `GhostRequiresDryRunAndConfirm`, `GhostEditInvalidatesDryRun`, `GhostConsumedOnlyOnCommit`, `NoDuplicateLiveIP`, `GitLeaseExclusiveWriter`, `NoLockLeakOnAbort`, `ExpectedHeadEnforced`, `HistoricalSnapshotsImmutable`, `UpdateNeverDeletesRunningVM`, `BatchRollbackAtomicity`, `LockReleasedOnTerminalState` | `18,218,100` | `4,013,195` | `32` | `exit 0` (`1m17s`, `conform` `exit 0`) |
| [StagedTransaction.tla](../specs/tla/StagedTransaction.tla) | [StagedTransactionOverlap3IP.cfg](../specs/tla/StagedTransactionOverlap3IP.cfg) · [staged_overlap_out_of_order_3ip_example.ndjson](../specs/tla/traces/staged_overlap_out_of_order_3ip_example.ndjson) (`15` obs) · [staged_overlap_3ip_reg_inversion_example.ndjson](../specs/tla/traces/staged_overlap_3ip_reg_inversion_example.ndjson) (`15` obs) · [staged_overlap_3ip_post_settle_restart_example.ndjson](../specs/tla/traces/staged_overlap_3ip_post_settle_restart_example.ndjson) (`15` obs) · [staged_overlap_3ip_rollback_restart_example.ndjson](../specs/tla/traces/staged_overlap_3ip_rollback_restart_example.ndjson) (`16` obs) | `TxIDs={tx1,tx2}`, `Resources={r1}`, `IPs={ip1,ip2,ip3}`, `MaxSpec=1`, `MaxRevs=4` | 위 13개 불변식 전수 동일 | `3,215,816` | `802,845` | `29` | `exit 0` (`08s`, `conform` `exit 0`) |
| [StagedTransaction.tla](../specs/tla/StagedTransaction.tla) | [StagedTransaction3Tx.cfg](../specs/tla/StagedTransaction3Tx.cfg) · [staged_partial_settle_recreate_3tx_example.ndjson](../specs/tla/traces/staged_partial_settle_recreate_3tx_example.ndjson) (`26` obs) | `TxIDs={tx1,tx2,tx3}`, `Resources={r1,r2}`, `IPs={ip1,ip2}`, `MaxSpec=1`, `MaxRevs=4`, `CONSTRAINT ThreeTxPartialSettleBound` | 위 13개 불변식 전수 동일 | `1,494,164` | `348,570` | `36` | `exit 0` (`10s`, `conform` `exit 0`) |
| [CherryPickRestore.tla](../specs/tla/CherryPickRestore.tla) | [CherryPickRestore.cfg](../specs/tla/CherryPickRestore.cfg) · [cherrypick_example.ndjson](../specs/tla/traces/cherrypick_example.ndjson) (`15` obs) · [cherrypick_deferred_release_example.ndjson](../specs/tla/traces/cherrypick_deferred_release_example.ndjson) (`9` obs) · [cherrypick_overlap_commit_example.ndjson](../specs/tla/traces/cherrypick_overlap_commit_example.ndjson) (`10` obs) | `Resources={r1,r2}`, `IPs={ip1,ip2}`, `Specs={1,2}`, `MaxRevs=5` | `TypeOK`, `UnrelatedRunningVMUntouched`, `NoDoubleIPAllocation`, `StaleSnapshotConflictRejected`, `HistoricalSnapshotsImmutable`, `LockReleasedOnTerminalState` | `774,242` | `400,521` | `14` | `exit 0` (`04s`, `conform` `exit 0`) |
| [CherryPickRestore.tla](../specs/tla/CherryPickRestore.tla) | [CherryPickRestoreOverlap3IP.cfg](../specs/tla/CherryPickRestoreOverlap3IP.cfg) · [cherrypick_overlap_3ip_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_example.ndjson) (`11` obs) · [cherrypick_overlap_3ip_reg_inversion_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_reg_inversion_example.ndjson) (`12` obs) · [cherrypick_overlap_3ip_post_settle_restart_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_post_settle_restart_example.ndjson) (`12` obs) · [cherrypick_overlap_3ip_rollback_restart_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_rollback_restart_example.ndjson) (`13` obs) | `Resources={r1}`, `IPs={ip1,ip2,ip3}`, `Specs={1}`, `MaxRevs=5` | 위 6개 불변식 전수 동일 | `54,635` | `30,046` | `14` | `exit 0` (`00s`, `conform` `exit 0`) |

### 5.3 핵심 불변식 의도적 결함 주입(Negative Mutation) 반례 검증 결과
임시 격리 사본(검증 직후 삭제 완료)에 핵심 블로커 결함을 주입했을 때 `everystate@0.4.6`이 모두 `EXIT_CODE=12` 반례로 즉시 검출함을 확인했다.

1. **`Degraded` 상태 도중(`ObserveNicCutoverOrStop`) `prevIP`를 조기 해제하도록 변조 (`review-ark-planning-1-r3` Finding 1 필수 검증):**
   - `EXIT_CODE=12` — `Error: Invariant NoDuplicateLiveIP is violated` (`2,714,791` generated / `624,586` distinct / depth `17`).
2. **`CompleteBatchRollback`에서 `resourceLastRev[r] = txCommitRev[t]` Lease 가드를 제거해 후속 커밋을 덮어쓰도록 변조 (`review-ark-control-plane-1-r2` Finding 2):**
   - `EXIT_CODE=12` — `Error: Invariant BatchRollbackAtomicity is violated` (`415,292` generated / `83,598` distinct / depth `11`).
3. **동일 IP에서 스펙(`specMap`)만 바꾼 Ghost 장바구니 편집 시 `ghostDryRunPassed = FALSE` 초기화를 생략하도록 변조 (`review-ark-planning-1-r3` Finding 2):**
   - `EXIT_CODE=12` — `Error: Invariant GhostEditInvalidatesDryRun is violated` (`592` generated / `317` distinct / depth `4`).
4. **`Update` 롤백이 직전 스펙(`prevSpec[t][r]`) 대신 실패한 신규 스펙(`committedSpec[r]`)을 기록하도록 변조 (`review-ark-planning-1-r2` Finding 2):**
   - `EXIT_CODE=12` — `Error: Invariant BatchRollbackAtomicity is violated` (`1,523,923` generated / `362,894` distinct / depth `15`).
5. **Cherry-Pick 롤백 Git 커밋(`CherryPickWatchdogRevert`)에서 런타임 신규 IP 소멸 관측 전에 신규 IP(`cpClaimedNewIP`)를 조기 해제하도록 변조 (`review-ark-planning-2-r1` Finding 1 필수 검증):**
   - `EXIT_CODE=12` — `Error: Invariant NoDoubleIPAllocation is violated` (`248,198` generated / `143,481` distinct / depth `10`).
6. **Staged/Immediate 커밋 직후 Watchdog 등록 전 인계 창(`CommittedUnwatched`)에서 기존 Pod 삭제(`ObservePriorPodDeleteDuringHandoff`)가 교체 목표 IP(`ipLock[desiredIP[r]]`)를 해제하도록 변조 (`review-ark-control-plane-4-r2` Finding 1 필수 검증):**
   - `EXIT_CODE=12` — `Error: Invariant NoDuplicateLiveIP is violated` (`804,815` generated / `184,232` distinct / depth `13`).
7. **Cherry-Pick 커밋 직후 Watchdog 등록 전 인계 창(`CommittedUnwatched`)에서 기존 Pod 삭제(`ObservePriorPodDeleteDuringCherryPickHandoff`)가 복구 목표 IP(`ipLock[cpDesiredIP]`)를 해제하도록 변조 (`review-ark-control-plane-5-r2` Finding 1 필수 검증):**
   - `EXIT_CODE=12` — `Error: Invariant NoDoubleIPAllocation is violated` (`67,115` generated / `40,298` distinct / depth `8`).
8. **선행 IP 교체 배치 정산(`BatchReconcileSucceeds`) 중 중첩 요청 임시 보호(`AcquireOverlappingPriorIPHold`)가 중단(`AbortOverlappingPriorIPHold`)될 때 보류 퇴역 IP(`deferredReleaseIP`) 재평가·해제를 생략하도록 변조 (`review-ark-control-plane-4-r3` Finding 1 필수 검증):**
   - `EXIT_CODE=12` — `Error: Invariant LockReleasedOnTerminalState is violated` (`2,791,446` generated / `639,262` distinct / depth `17`).
9. **3-IP 중첩 `Update`(`ip1 -> ip2 -> ip3`, `StagedTransactionOverlap3IP.cfg`)에서 후행 배치가 먼저 정산될 때 대체된 선행 배치의 퇴역 IP(`supersededRetiredIPs`) 재평가·해제를 생략하도록 변조 (`review-ark-control-plane-6-r1`·`7-r1` 필수 검증):**
   - `EXIT_CODE=12` — `Error: Invariant LockReleasedOnTerminalState is violated` (`643,354` generated / `188,595` distinct / depth `15`).
10. **3-IP 중첩 `Update`(`StagedTransactionOverlap3IP.cfg`)에서 후행 배치가 정산(`Done`/`Reverted`)되어 퇴역 IP를 반납한 뒤 미정산 선행 레코드(`Monitoring`/`Degraded`)가 남아 있는 시점의 재시작(`PostSettleRestartRecover`)이 대체 여부(`resourceLastRev[r] = txCommitRev[x]`)를 확인하지 않고 퇴역 IP를 재예약하도록 변조 (`review-ark-planning-5-r2`·`r3` 및 `review-ark-control-plane-6-r2`·`7-r2` 필수 검증):**
    - `EXIT_CODE=12` — `Error: Invariant LockReleasedOnTerminalState is violated` (`423,298` generated / `130,343` distinct / depth `14`).
11. **3-IP 중첩 `Update`(`StagedTransactionOverlap3IP.cfg`)에서 선행 배치(`tx1: ip1 -> ip2`)가 `CommittedUnwatched`에 머문 사이 후행 배치(`tx2: ip2 -> ip3`)가 먼저 커밋·등록·정산된 뒤 뒤늦게 실행된 `RegisterBatchWatchdog(tx1)`(`CompleteWatchdogHandoff`)이 이미 대체된 퇴역 IP 반납을 생략하도록 변조 (`review-ark-planning-6-r1` 및 `review-ark-control-plane-10-r1`·`12-r1` 필수 검증):**
    - `EXIT_CODE=12` — `Error: Invariant LockReleasedOnTerminalState is violated` (`272,143` generated / `87,523` distinct / depth `13`).
    - 동일 인계 창(`tx1: Update ip1 -> ip2`, `CommittedUnwatched`)에서 후행 `Delete`(`tx2`)가 먼저 커밋·종료·정산(`Done`, `desiredIP[r] = "None"`)된 뒤 뒤늦게 실행된 `CompleteWatchdogHandoff(tx1)`이 `handoffRetiredIPs`(`ip1`·`ip2`) 해제를 생략하도록 변조 (`review-ark-planning-6-r2` 및 `review-ark-control-plane-12-r2` 필수 검증): `EXIT_CODE=12` — `Error: Invariant LockReleasedOnTerminalState is violated` (`2-IP`: `1,682,686` generated / `357,522` distinct / depth `12`, `06s`; `3-IP`: `212,424` generated / `67,346` distinct / depth `12`, `00s`).
12. **선행 IP 스왑 정산(`SettleLiveIPSwap`) 중 중첩 Cherry-Pick(`AcquireCherryPickLockAndLease`)이 Lease 실패(`AbortGitCommitFailure`)로 중단될 때 보류 퇴역 IP(`cpDeferredReleaseIP`) 재평가·해제를 생략하도록 변조 (`review-ark-control-plane-5-r3` Finding 1 필수 검증):**
    - `EXIT_CODE=12` — `Error: Invariant LockReleasedOnTerminalState is violated` (`81,612` generated / `51,015` distinct / depth `8`).
13. **3-IP 중첩 Cherry-Pick(`ip1 -> ip2 -> ip3`, `CherryPickRestoreOverlap3IP.cfg`)에서 복구가 선행 스왑을 추월해 먼저 정산(`ObserveCherryPickCutover`)될 때 선행 스왑의 과거 IP(`priorSwapOldIP`) 해제를 생략하도록 변조 (`review-ark-planning-5-r1`·`review-ark-control-plane-8-r1` 필수 검증):**
    - `EXIT_CODE=12` — `Error: Invariant LockReleasedOnTerminalState is violated` (`27,388` generated / `18,055` distinct / depth `10`).
14. **3-IP 중첩 Cherry-Pick(`CherryPickRestoreOverlap3IP.cfg`)에서 추월 정산(`Completed`/`RolledBack`) 뒤 미정산 선행 스왑 레코드(`priorSwapActive = TRUE`)가 남아 있는 시점의 재시작(`PostSettleRestartRecover`)이 선행 스왑의 퇴역 IP(`priorSwapOldIP`, `priorSwapNewIP`)를 재예약하도록 변조 (`review-ark-planning-5-r2`·`r3` 및 `review-ark-control-plane-8-r2` 필수 검증):**
    - `EXIT_CODE=12` — `Error: Invariant LockReleasedOnTerminalState is violated` (`28,693` generated / `18,788` distinct / depth `10`).
15. **3-IP 중첩 Cherry-Pick(`CherryPickRestoreOverlap3IP.cfg`)에서 선행 스왑(`ip1 -> ip2`)이 `priorSwapRegistered = FALSE`인 사이 Cherry-Pick(`ip2 -> ip3`)이 먼저 정산된 뒤 뒤늦게 실행된 `RegisterPriorSwapWatchdog`가 대체된 퇴역 IP 반납을 생략하도록 변조 (`review-ark-planning-7-r1` 및 `review-ark-control-plane-14-r1` 필수 검증):**
    - `EXIT_CODE=12` — `Error: Invariant LockReleasedOnTerminalState is violated` (`29,306` generated / `18,836` distinct / depth `10`).

---

## 6. `everystate conform` JSONL 트레이스 이벤트 스키마 및 예제 시나리오

검증된 체크인 트레이스는 다음 상대 경로에 수록되어 있다.
- **StagedTransaction (`9`종):** [staged_example.ndjson](../specs/tla/traces/staged_example.ndjson) (`30`개 관측치), [staged_deferred_release_example.ndjson](../specs/tla/traces/staged_deferred_release_example.ndjson) (`18`개 관측치), [staged_partial_supersede_restart_example.ndjson](../specs/tla/traces/staged_partial_supersede_restart_example.ndjson) (`23`개 관측치), [staged_update_delete_reg_inversion_example.ndjson](../specs/tla/traces/staged_update_delete_reg_inversion_example.ndjson) (`14`개 관측치), [staged_overlap_out_of_order_3ip_example.ndjson](../specs/tla/traces/staged_overlap_out_of_order_3ip_example.ndjson) (`15`개 관측치), [staged_overlap_3ip_reg_inversion_example.ndjson](../specs/tla/traces/staged_overlap_3ip_reg_inversion_example.ndjson) (`15`개 관측치), [staged_overlap_3ip_post_settle_restart_example.ndjson](../specs/tla/traces/staged_overlap_3ip_post_settle_restart_example.ndjson) (`15`개 관측치), [staged_overlap_3ip_rollback_restart_example.ndjson](../specs/tla/traces/staged_overlap_3ip_rollback_restart_example.ndjson) (`16`개 관측치), [staged_partial_settle_recreate_3tx_example.ndjson](../specs/tla/traces/staged_partial_settle_recreate_3tx_example.ndjson) (`26`개 관측치)
- **CherryPickRestore (`7`종):** [cherrypick_example.ndjson](../specs/tla/traces/cherrypick_example.ndjson) (`15`개 관측치), [cherrypick_deferred_release_example.ndjson](../specs/tla/traces/cherrypick_deferred_release_example.ndjson) (`9`개 관측치), [cherrypick_overlap_commit_example.ndjson](../specs/tla/traces/cherrypick_overlap_commit_example.ndjson) (`10`개 관측치), [cherrypick_overlap_3ip_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_example.ndjson) (`11`개 관측치), [cherrypick_overlap_3ip_reg_inversion_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_reg_inversion_example.ndjson) (`12`개 관측치), [cherrypick_overlap_3ip_post_settle_restart_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_post_settle_restart_example.ndjson) (`12`개 관측치), [cherrypick_overlap_3ip_rollback_restart_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_rollback_restart_example.ndjson) (`13`개 관측치)

- [staged_example.ndjson](../specs/tla/traces/staged_example.ndjson) 전체 검증 시퀀스 (`30` observations):
  1. 초기 상태(`treeRev = 0`) -> `tx1` 즉시 `Create r1(ip1, spec=1)` 커밋(`desiredIP[r1] = "ip1"`, `liveIP[r1] = "None"`, `Provisioning`) -> `ObserveNicCutoverOrStop(tx1, r1)`로 런타임 IP 부착(`liveIP[r1] = "ip1"`, `Running`) -> `BatchReconcileSucceeds(tx1)`.
  2. `tx2` `CompileJevGhostIntent`로 Ghost 초안 `"gd1"`(`[Update r1 -> (ip2, spec=2)]`) 발급 -> `ValidateGhostBlueprint(tx2)` 통과(`head = 1`).
  3. **동일 IP 스펙 단독 편집(`EditDraftCart(tx2)`):** 교체 목표 IP(`ip2`)를 그대로 유지한 채 `r1`의 스펙만 `2 -> 1`로 수정(`ghostDryRunPassed = false`, `txSourceGhostID = "gd1"` 유지) -> ID 누락/미재검증 커밋 시도 `RejectDraftGhostCommitWithoutID(tx2)` 거부(`ghostRejectObserved = true`).
  4. `RevalidateGhostDraft(tx2)`(`ValidateTransaction(ghost_draft_id="gd1")`)로 새 스펙 다이제스트(`ghostBoundReqSpec[r1] = 1`)·`head = 1` 재검증 -> `ConfirmGhostAndBeginCommit(tx2)` 승인(`ghostStatus = "InFlight"`) -> Dual-Hold(`ip1` + `ip2`) 락 및 `Lease` 획득 -> 일시적 커밋 실패 `AbortGitCommitFailure(tx2)` 발생 시 `ip2` 해제 및 `ghostStatus = "Issued"` 복원.
  5. 동일 `"gd1"`으로 재승인·재시도 -> `CommitBatchUnderLease(tx2)` 성공(`treeRev = 2`, `txPhase[tx2] = "CommittedUnwatched"`, `desiredIP[r1] = "ip2"`, `liveIP[r1] = "ip1"`) -> **Watchdog 등록 전 인계 창에서 기존 Pod 삭제 관측 `ObservePriorPodDeleteDuringHandoff(tx2, r1)`(`clusterState[r1] = "Provisioning"`, `liveIP[r1] = "None"`이나 `ipLock = {ip1:"r1", ip2:"r1"}` 모두 유지) 및 경쟁 요청 IP 선점 시도 거부 `AttemptCompetingIPClaimDuringHandoff(tx2, r2, ip2)`** -> 커밋 직후 크래시 `PostCommitCrashBeforeWatchdog` 및 `PostCommitCrashRecover` 복구.
  6. **`Degraded` -> 후보 Pod `ip2` 부착 -> 치명적 롤백 -> `RollingBackRuntime` -> `Reverted`:** 일시 장애 `BatchTransientDegraded(tx2)`(`Degraded`) -> `ObserveNicCutoverOrStop(tx2, r1)`으로 후보 Pod `ip2` 부착 관측(`Running`, `liveIP[r1] = "ip2"`이나 **롤백 대비 `ipLock[ip1] = r1` 계속 유지**) -> 치명적 실패 악화 `BatchFatalFailureTriggersRevert(tx2)`(`Restoring`) -> `CompleteBatchRollback(tx2)`(`resourceLastRev == 2` 검증 후 `treeRev = 3` 전진 복원 커밋, **`desiredIP[r1] = "ip1"`로 되돌리되 후보 Pod가 점유 중인 `txClaimedIPs = {ip2}` 잠금을 유지한 채 `RollingBackRuntime` 진입**) -> `ObserveNicCutoverOrStop(tx2, r1)`에서 `ip1` 복귀·`ip2` 분리 확인 후 비로소 `ip2` 해제 및 `"Reverted"` 종결.
- [staged_deferred_release_example.ndjson](../specs/tla/traces/staged_deferred_release_example.ndjson) 보류 퇴역 IP 해제 검증 시퀀스 (`18` observations):
  - `tx1` 즉시 `Create r1(ip1, spec=1)` 정산(`Done`) -> `tx2` 즉시 `Update r1 -> (ip2, spec=2)` 커밋·인계 중 기존 Pod 삭제·Watchdog 등록·신규 `ip2` 부착(`Monitoring`, `liveIP[r1] = "ip2"`, `ipLock = {ip1:"r1", ip2:"r1"}`) -> 후행 중첩 요청이 퇴역 예정 `ip1`에 임시 보호 설정 `AcquireOverlappingPriorIPHold(tx2, r1)`(`overlapHoldRes = "r1"`, `overlapHoldIP = "ip1"`) -> 선행 `tx2` 정산 `BatchReconcileSucceeds(tx2)`(`Done`, 임시 보호 때문에 `ip1` 해제를 건너뛰고 `deferredReleaseIP = ["ip1"]` 기록) -> 후행 요청 중단 `AbortOverlappingPriorIPHold`(`overlapHoldIP = "None"`, `deferredReleaseIP = []`, 재평가를 통해 `ipLock[ip1] = "Free"` 해제 완료).
- [staged_partial_supersede_restart_example.ndjson](../specs/tla/traces/staged_partial_supersede_restart_example.ndjson) 다중 리소스 배치(`{r1, r2}`) 부분 대체 뒤 재시작 복구 시 비대체 멤버 보호 유지 시퀀스 (`23` observations):
  - `tx2`가 `{r1: Update, r2: Create(ip2)}`를 커밋해 `Monitoring`(`r2` `Provisioning`)인 동안 후행 `tx1`이 `r1`만 갱신해 `Done` 정산 -> 컨트롤 플레인 재시작 `PostSettleRestartRecover` 수행 시 대체된 `r1` 청구분은 제거하되 비대체 멤버 `r2`(`resourceLastRev[r2] = txCommitRev[tx2]`) 보호를 유지(`txPhase[tx2] = "Monitoring"`, `txClaimedIPs[tx2] = ["ip2"]`, `ipLock[ip2] = "r2"`) -> `ObserveNicCutoverOrStop(tx2, r2)` 및 `BatchReconcileSucceeds(tx2)`로 정상 수렴.
- [staged_update_delete_reg_inversion_example.ndjson](../specs/tla/traces/staged_update_delete_reg_inversion_example.ndjson) 미등록 선행 `Update` 위 후속 `IMMEDIATE Delete` 선커밋·선정산 뒤 역순 `RegisterBatchWatchdog` 양측 IP 해제 시퀀스 (`14` observations):
  - `SeedRunningWorkload(r1, ip1, 1)` -> `tx1` 즉시 `Update r1 -> (ip2, spec=1)` 커밋(`txPhase[tx1] = "CommittedUnwatched"`, `desiredIP[r1] = "ip2"`, `liveIP[r1] = "ip1"`, `ipLock = {ip1:"r1", ip2:"r1"}`) -> `tx1` Watchdog 등록 전 `tx2` 즉시 `Delete r1` 락·커밋(`txCommitRev[tx2] = 3`, `desiredIP[r1] = "None"`, `clusterState[r1] = "Deleting"`) 및 `RegisterBatchWatchdog(tx2)`(`Monitoring`) -> 런타임 종료 `ObserveNicCutoverOrStop(tx2, r1)`(`clusterState[r1] = "Deleted"`, `liveIP[r1] = "None"`) 및 선정산 `BatchReconcileSucceeds(tx2)`(`txPhase[tx2] = "Done"`, 미등록 `tx1` 인계 보호로 `ip1`·`ip2` 유지) -> 뒤늦은 선행 등록 `RegisterBatchWatchdog(tx1)`(`CompleteWatchdogHandoff`가 `tx1`을 `"Done"`으로 자동 정산하며 `ip1`·`ip2`를 동시에 `"Free"`로 해제).
- [staged_overlap_out_of_order_3ip_example.ndjson](../specs/tla/traces/staged_overlap_out_of_order_3ip_example.ndjson) 3-IP 중첩 `Update` 역순 정산 시 대체된 선행 IP 해제 검증 시퀀스 (`15` observations):
  - `SeedRunningWorkload(r1, ip1, 1)` -> `tx1` 즉시 `Update r1 -> (ip2, spec=1)` 커밋·Watchdog 등록(`Monitoring`, `desiredIP[r1] = "ip2"`, `liveIP[r1] = "ip1"`) -> 선행 정산 전 `tx2` 즉시 `Update r1 -> (ip3, spec=1)` 커밋·Watchdog 등록(`Monitoring`, `desiredIP[r1] = "ip3"`, `ipLock = {ip1:"r1", ip2:"r1", ip3:"r1"}`) -> 후행 `tx2` 전환 관측 `ObserveNicCutoverOrStop(tx2, r1)`(`liveIP[r1] = "ip3"`) 및 선 정산 `BatchReconcileSucceeds(tx2)`(`ip1`·`ip2` 동시 해제, `ipLock = {ip1:"Free", ip2:"Free", ip3:"r1"}`) -> 대체된 `tx1` 후행 정산 `BatchReconcileSucceeds(tx1)`(`Done`, `ip3` 유지).
- [staged_overlap_3ip_reg_inversion_example.ndjson](../specs/tla/traces/staged_overlap_3ip_reg_inversion_example.ndjson) 3-IP 중첩 `Update` 역순 Watchdog 등록(`tx2` 선등록 -> `tx1` 후등록) 시 Git 커밋 순서(`txCommitRev`) 기반 대체 정산 및 재기동 복구 시퀀스 (`15` observations):
  - `SeedRunningWorkload(r1, ip1, 1)` -> `tx1` 즉시 `Update r1 -> (ip2, spec=1)` 커밋(`txPhase[tx1] = "CommittedUnwatched"`, `txCommitRev[tx1] = 2`) -> `tx1` Watchdog 등록 전에 `tx2` 즉시 `Update r1 -> (ip3, spec=1)` 락·커밋(`txCommitRev[tx2] = 3`) 및 선등록 `RegisterBatchWatchdog(tx2)`(`txPhase[tx2] = "Monitoring"`, `txPhase[tx1] = "CommittedUnwatched"`) -> 뒤늦은 선행 등록 `RegisterBatchWatchdog(tx1)`(`txPhase[tx1] = "Monitoring"`, 불변 `txCommitRev[tx1] = 2 < 3` 유지) -> `ObserveNicCutoverOrStop(tx2, r1)`(`liveIP[r1] = "ip3"`) 및 `BatchReconcileSucceeds(tx2)`(`txCommitRev` 순서에 따라 `ip1`·`ip2` 동시 해제 `ipLock = {ip1:"Free", ip2:"Free", ip3:"r1"}`) -> 컨트롤 플레인 재시작 `PostSettleRestartRecover`(`tx1`을 `"Done"`으로 자동 정산하며 `ip1`·`ip2` `"Free"` 및 `ip3 = "r1"` 보존).
- [staged_overlap_3ip_post_settle_restart_example.ndjson](../specs/tla/traces/staged_overlap_3ip_post_settle_restart_example.ndjson) 3-IP 추월 정산 완료(`Done`) 뒤 미정산 선행 배치(`Monitoring`) 상태에서의 컨트롤 플레인 재시작 복구 시퀀스 (`15` observations):
  - `SeedRunningWorkload(r1, ip1, 1)` -> `tx1` `Update r1 -> ip2` (`Monitoring`) -> `tx2` `Update r1 -> ip3` (`Monitoring`) -> `ObserveNicCutoverOrStop(tx2, r1)` -> `BatchReconcileSucceeds(tx2)`(`tx2 = "Done"`, `tx1 = "Monitoring"` 미정산 유지, `ipLock = {ip1:"Free", ip2:"Free", ip3:"r1"}`) -> 컨트롤 플레인 재시작 `PostSettleRestartRecover`(`crashUsed = true`, 대체된 `tx1`을 `"Done"`으로 자동 정산하며 `ip1`·`ip2` 재예약 없이 `"Free"` 유지, `ip3 = "r1"` 보존).
- [staged_overlap_3ip_rollback_restart_example.ndjson](../specs/tla/traces/staged_overlap_3ip_rollback_restart_example.ndjson) 3-IP 미정산 선행 배치(`ip1 -> ip2`) 위 중첩 후행 배치(`ip2 -> ip3`) 치명적 롤백 수렴(`Reverted`) 및 직후 컨트롤 플레인 재시작 복구 시퀀스 (`16` observations):
  - `SeedRunningWorkload(r1, ip1, 1)` -> `tx1` `Update r1 -> ip2` (`Monitoring`, `txCommitRev[tx1] = 2`) -> 선행 미정산 상태에서 `tx2` `Update r1 -> ip3` (`Monitoring`, `ipLock = {ip1:"r1", ip2:"r1", ip3:"r1"}`) -> `BatchFatalFailureTriggersRevert(tx2)`(`Restoring`) -> `CompleteBatchRollback(tx2)`(`rollbackCommitRev[tx2] = 4`, `resourceLastRev[r1] = 4 > 2`, `desiredIP[r1] = "ip2"`, `RollingBackRuntime` 동안 `ip1`·`ip2`·`ip3` 잠금 유지) -> `ObserveNicCutoverOrStop(tx2, r1)`(`liveIP[r1] = "ip2"` 복귀 확인, `tx2 = "Reverted"`, 대체된 `tx1`의 `ip1`과 `tx2` 폐기 `ip3` 동시 해제 `ipLock = {ip1:"Free", ip2:"r1", ip3:"Free"}`) -> 컨트롤 플레인 재시작 `PostSettleRestartRecover`(`tx1`을 `"Done"`으로 자동 정산하며 `ip1`·`ip3` `"Free"` 및 `ip2 = "r1"` 보존).
- [staged_partial_settle_recreate_3tx_example.ndjson](../specs/tla/traces/staged_partial_settle_recreate_3tx_example.ndjson) 3-트랜잭션 다중 멤버 배치(`[r1, r2]`) 중 단일 멤버 `Delete` 정산·IP 반납 직후 미정산 형제 멤버(`r2`) 진행 중 동일 이름·IP 재생성(`Create`) 및 양측 수렴 시퀀스 (`26` observations):
  - `tx1` Staged `Create [r1 -> ip1, r2 -> ip2]` 커밋·Watchdog 등록(`Monitoring`, `txCommitRev[tx1] = 1`) 및 `ObserveNicCutoverOrStop(tx1, r1)`(`r1` `Running`, `r2` `Provisioning` 미정산 유지) -> `tx2` 즉시 `Delete r1` 락·커밋(`txCommitRev[tx2] = 2`)·등록·런타임 종료·정산 `BatchReconcileSucceeds(tx2)`(`txPhase[tx2] = "Done"`, `ipLock = {ip1:"Free", ip2:"r2"}`, `tx1`은 `r2` 때문에 계속 `"Monitoring"`) -> `tx3` 즉시 `Create r1 -> (ip1, spec=1)`이 대체된 `tx1` 멤버에 막히지 않고 `~ResourceHasNonSupersededUnsettledTx(r1)` 통과로 락·`Lease`·커밋(`txCommitRev[tx3] = 3`)·등록·기동·정산(`Done`, `ipLock = {ip1:"r1", ip2:"r2"}`) -> `tx1` 비대체 형제 멤버 `ObserveNicCutoverOrStop(tx1, r2)` 및 `BatchReconcileSucceeds(tx1)`(`Done`).
- [cherrypick_example.ndjson](../specs/tla/traces/cherrypick_example.ndjson) 전체 검증 시퀀스 (`15` observations):
  - `r1(ip1, spec=1)` 생성 -> 삭제 -> `r1(ip2, spec=2)` 재생성 -> `rev = 1` 스냅샷 스크러빙·시뮬레이션 -> Dual-Hold(`ip1` + `ip2`) 및 `Lease` 내부 `expected_head` 검증 복원 커밋(`CommitCherryPickUnderLease`: `desiredIP[r1] = "ip1"` 갱신, **`liveIP[r1] = "ip2"` 유지, `cpPhase = "CommittedUnwatched"`**) -> **Watchdog 등록 전 인계 창에서 기존 Pod 삭제 관측(`ObservePriorPodDeleteDuringCherryPickHandoff`: `liveState[r1] = "Deleted"`, `liveIP[r1] = "None"`으로 전환되나 `ipLock = {ip1:"r1", ip2:"r1"}` 유지) 및 경쟁 요청 IP 선점 시도 거부(`AttemptCompetingIPClaimDuringCherryPickHandoff(r2, ip1)`)** -> 커밋 직후 크래시 및 `PostCommitCrashRecover` 복구(`Reconciling`) -> 후보 Pod/VMI 신규 `ip1` 부착 관측(`ObserveCandidatePodAttachedNewIP`: `liveIP[r1] = "ip1"`) -> 치명적 실패로 인한 롤백 Git 커밋(`CherryPickWatchdogRevert`: `desiredIP[r1] = "ip2"` 원복, **`liveIP[r1] = "ip1"` 및 `ipLock[ip1] = r1` 유지한 채 `RollingBackRuntime` 진입**) -> 지연된 런타임 전환·신규 `ip1` 소멸 관측(`ObserveRollbackCutoverOrStop`: `liveIP[r1] = "ip2"` 복귀 후 비로소 `ip1` 해제 및 `RolledBack` 종결).
- [cherrypick_deferred_release_example.ndjson](../specs/tla/traces/cherrypick_deferred_release_example.ndjson) 중첩 Cherry-Pick 중단 시 보류 과거 IP 해제 검증 시퀀스 (`9` observations):
  - `LiveCreate(r1, ip1, 1)` -> 선행 IP 교체 커밋 `LiveBeginIPSwap(r1, ip2)`(`priorSwapRegistered = false`) 및 `RegisterPriorSwapWatchdog`(`priorSwapRegistered = true`, `ipLock = {ip1:"r1", ip2:"r1"}`) -> `rev = 1`(`ip1`) 스냅샷 스크러빙·시뮬레이션 통과 -> `AcquireCherryPickLockAndLease`(`cpPhase = "LeaseHeld"`, `cpDesiredIP = "ip1"`, `cpPrevIP = "ip2"`) -> 선행 스왑 정산 `SettleLiveIPSwap`(`liveIP[r1] = "ip2"`, `priorSwapActive = false`, `cpDeferredReleaseIP = "ip1"` 기록 및 `ipLock[ip1] = "r1"` 유지) -> 복구 커밋 실패 중단 `AbortGitCommitFailure`(`cpPhase = "Aborted"`, `cpDeferredReleaseIP = "None"`, `ipLock[ip1] = "Free"` 해제 완료).
- [cherrypick_overlap_commit_example.ndjson](../specs/tla/traces/cherrypick_overlap_commit_example.ndjson) 선행 스왑 `Monitoring` 중 2-IP Cherry-Pick 성공 커밋·추월 정산 시퀀스 (`10` observations):
  - `LiveCreate(r1, ip1, 1)` -> `LiveBeginIPSwap(r1, ip2)` -> `RegisterPriorSwapWatchdog`(`priorSwapActive = true`, `priorSwapRegistered = true`) -> `ScrubRevisionSnapshot(1, r1)` -> `SimulateCherryPickPass` -> `AcquireCherryPickLockAndLease` -> 선행 정산 전 `CommitCherryPickUnderLease`(`desiredIP[r1] = "ip1"`) -> `RegisterCherryPickWatchdog` -> `ObserveCherryPickCutover`(`Completed`, 선행 미결 상태 `priorSwapActive = true` 유지하되 퇴역 `ip2` 해제, `ipLock = {ip1:"r1", ip2:"Free"}`).
- [cherrypick_overlap_3ip_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_example.ndjson) 선행 스왑 `Monitoring` 중 3-IP Cherry-Pick 추월 정산 시퀀스 (`11` observations):
  - `LiveCreate(r1, ip3, 1)`(`rev = 1`) -> `LiveSwapSettledIP(r1, ip1)`(`rev = 2`) -> `LiveBeginIPSwap(r1, ip2)`(`rev = 3`) -> `RegisterPriorSwapWatchdog`(`priorSwapRegistered = true`, `ipLock = {ip1:"r1", ip2:"r1", ip3:"Free"}`) -> `ScrubRevisionSnapshot(1, r1)`(`ip3`) -> `SimulateCherryPickPass` -> `AcquireCherryPickLockAndLease`(`ipLock = {ip1:"r1", ip2:"r1", ip3:"r1"}`) -> `CommitCherryPickUnderLease`(`rev = 4`) -> `RegisterCherryPickWatchdog` -> `ObserveCherryPickCutover`(`Completed`, `ip1`·`ip2` 동시 해제 `ipLock = {ip1:"Free", ip2:"Free", ip3:"r1"}`).
- [cherrypick_overlap_3ip_reg_inversion_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_reg_inversion_example.ndjson) 선행 스왑 미등록 인계 창(`priorSwapRegistered = false`) 도중 3-IP Cherry-Pick 선커밋·선등록 뒤 역순 `RegisterPriorSwapWatchdog` 및 추월 정산·재기동 복구 시퀀스 (`12` observations):
  - `LiveCreate(r1, ip3, 1)`(`rev = 1`) -> `LiveSwapSettledIP(r1, ip1)`(`rev = 2`) -> `LiveBeginIPSwap(r1, ip2)`(`rev = 3`, `priorSwapActive = true`, `priorSwapRegistered = false`) -> 선행 Watchdog 등록 전에 `ScrubRevisionSnapshot(1, r1)` -> `SimulateCherryPickPass` -> `AcquireCherryPickLockAndLease` -> `CommitCherryPickUnderLease`(`rev = 4`, `cpDesiredIP = "ip3"`) -> `RegisterCherryPickWatchdog`(`cpPhase = "Reconciling"`, 여전히 `priorSwapRegistered = false`) -> 뒤늦은 선행 등록 `RegisterPriorSwapWatchdog`(`priorSwapRegistered = true`, `ipLock = {ip1:"r1", ip2:"r1", ip3:"r1"}`) -> `ObserveCherryPickCutover`(`Completed`, Git 커밋 순서에 따라 `ip1`·`ip2` 동시 해제 `ipLock = {ip1:"Free", ip2:"Free", ip3:"r1"}`) -> 컨트롤 플레인 재시작 `PostSettleRestartRecover`(`priorSwapActive = false`, `priorSwapRegistered = false`, `ip1`·`ip2` `"Free"` 및 `ip3 = "r1"` 보존).
- [cherrypick_overlap_3ip_post_settle_restart_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_post_settle_restart_example.ndjson) 3-IP Cherry-Pick 추월 정산 완료(`Completed`) 뒤 미정산 선행 스왑 상태에서의 컨트롤 플레인 재시작 복구 시퀀스 (`12` observations):
  - 3-IP 추월 정산 직후(`cpPhase = "Completed"`, `priorSwapActive = true`, `priorSwapRegistered = true`, `ipLock = {ip1:"Free", ip2:"Free", ip3:"r1"}`) 컨트롤 플레인 재시작 `PostSettleRestartRecover` 수행 -> 대체된 선행 스왑 레코드를 자동 정산(`priorSwapActive = false`, `priorSwapRegistered = false`)하면서 퇴역 `ip1`·`ip2`를 절대 재예약하지 않고 `"Free"`로 보존(`ip3 = "r1"` 유지).
- [cherrypick_overlap_3ip_rollback_restart_example.ndjson](../specs/tla/traces/cherrypick_overlap_3ip_rollback_restart_example.ndjson) 3-IP 미정산 선행 스왑(`ip1 -> ip2`) 위 중첩 Cherry-Pick(`ip2 -> ip3`) 롤백 수렴(`RolledBack`) 및 직후 컨트롤 플레인 재시작 복구 시퀀스 (`13` observations):
  - `LiveCreate(r1, ip3, 1)`(`rev = 1`) -> `LiveSwapSettledIP(r1, ip1)`(`rev = 2`) -> `LiveBeginIPSwap(r1, ip2)`(`rev = 3`) -> `RegisterPriorSwapWatchdog`(`priorSwapRegistered = true`) -> `ScrubRevisionSnapshot(1, r1)`(`ip3`) -> `SimulateCherryPickPass` -> `AcquireCherryPickLockAndLease` -> `CommitCherryPickUnderLease`(`rev = 4`) -> `RegisterCherryPickWatchdog` -> `CherryPickWatchdogRevert`(`rev = 5`, `desiredIP[r1] = "ip2"`, `RollingBackRuntime` 동안 `ip1`·`ip2`·`ip3` 잠금 유지) -> `ObserveRollbackCutoverOrStop`(`liveIP[r1] = "ip2"` 복귀 확인, `cpPhase = "RolledBack"`, `ip1`·`ip3` 동시 해제 `ipLock = {ip1:"Free", ip2:"r1", ip3:"Free"}`) -> 컨트롤 플레인 재시작 `PostSettleRestartRecover`(`priorSwapActive = false`, `priorSwapRegistered = false` 자동 정산 및 `ip1`·`ip3` `"Free"`, `ip2 = "r1"` 보존).

### 6.1 Go 런타임 RPC 트레이스 매핑 규칙 (`ark-control-plane/pkg/trace/recorder.go`)
- 별도 테스트 전용 모의 상태기가 아니라 실제 `TransactionService`, `IntentService`, `NetworkDiagnosticsService`, `PatchBayService`, `TimeMachineService` 핸들러와 `BatchWatchdog`·`RecoverPendingBatches` 실행 경로에서 직접 JSONL 관측치를 방출하여 `everystate@0.4.6 conform`으로 검증한다.
- 맵 형태 상태 변수(`txPhase`, `ipLock`, `clusterState`, `liveIP`, `desiredIP` 등) 기록 시 `.cfg` 도메인 전체 키(`tx1`, `tx2` / `r1`, `r2` / `ip1`, `ip2`)를 빠짐없이 직렬화한다.

---

## 7. 리스크 점검 (`$pstack-interrogate`) 및 범위 외 항목 (Out of Scope)

### 7.1 핵심 리스크 및 방어책
- **실행 중 워크로드 및 `Degraded` 롤백 시 구·신규 IP 조기 재할당 리스크:** `Monitoring`·`Degraded` 동안 종료·전환이 관측되더라도 롤백 가능 기간에는 `prevIP`를 절대 해제하지 않고 `BatchReconcileSucceeds`(`Done`)에서만 해제하며, 롤백(`RollingBackRuntime`) 진입 시에도 모든 신규 선점 IP(`txClaimedIPs`)를 실제 분리 관측 전까지 유지한다. 또한 `CompleteBatchRollback`은 `Lease` 내부에서 `resourceLastRev == txCommitRev`를 확인해 후속 변경이 있는 리소스를 절대 덮어쓰지 않는다(`RollbackConflict`).
- **Ghost 스펙 변조·우회·조기 소비·인덱스 누적 리스크:** `operations_digest`에 전체 스펙(`txReqSpec`/`ghostBoundReqSpec`)을 포함해 동일 IP 스펙 단독 변경 시에도 재검증을 강제하고, `source_ghost_draft_id`와 활성 다이제스트 인덱스로 일반 커밋 우회를 차단하며, `Issued -> InFlight -> Consumed` 2단계 전이와 보존 기한 경과 레코드·인덱스 동시 GC를 적용한다.
- **`UPDATE` 필드 유실 및 TOCTOU 덮어쓰기 리스크:** `ai-jev-mcp`의 `patch_update`와 Patch-Bay의 `partial_nic_rewire` 모두 비어 있지 않은 `expected_resource_revision_id`를 강제하고 `gitengine.Lease` 내부에서 원본 전체 스펙에 병합한다.

### 7.2 범위 외 항목 (Out of Scope)
- 동일 배치 안에서의 삭제-후-즉시 동일 IP 재할당(별도 후속 트랜잭션으로 분리).
- 멀티 테넌트 교차 트랜잭션 및 무승인 자율 실행형 AI 에이전트 루프.
- UI 내 원시 Git diff, 브랜치명, Kubernetes YAML 파일 경로 노출.

---

## 8. 권장 릴리스·CI 검증 게이트

1. **`ark-planning` (`PR #3` ~ `PR #9` + `PR #7`, `feat/phase5-cherrypick-deferred-release-tla`):** `docs/PHASE5_DESIGN.md` (상대 링크 전용), `specs/tla/{StagedTransaction,CherryPickRestore}.{tla,cfg}`, `specs/tla/{StagedTransactionOverlap3IP,StagedTransaction3Tx,CherryPickRestoreOverlap3IP}.cfg`, `specs/tla/traces/{staged_example,staged_deferred_release_example,staged_partial_supersede_restart_example,staged_update_delete_reg_inversion_example,staged_overlap_out_of_order_3ip_example,staged_overlap_3ip_reg_inversion_example,staged_overlap_3ip_post_settle_restart_example,staged_overlap_3ip_rollback_restart_example,staged_partial_settle_recreate_3tx_example,cherrypick_example,cherrypick_deferred_release_example,cherrypick_overlap_commit_example,cherrypick_overlap_3ip_example,cherrypick_overlap_3ip_reg_inversion_example,cherrypick_overlap_3ip_post_settle_restart_example,cherrypick_overlap_3ip_rollback_restart_example}.ndjson` 및 PR 워크플로(9개 `.cfg` 전수 `everystate -workers auto` `exit 0` + 16개 예제 트레이스 `conform` `exit 0`).
2. **`ark-proto` (`PR #1`, 승인 완료):** 부가 서비스(`NetworkDiagnosticsService`, `PatchBayService`, `TimeMachineService`, `IntentService`) 분리, 기존 서비스(`NetworkService`/`ActivityService`/`TransactionService`) 100% 보존 및 `source_ghost_draft_id`, `patch_update`, `ValidateTransaction.{ghost_draft_id,operations_digest}` 반영.
3. **`ark-plugins`:** `ai-jev-mcp` 패치 전용 `UPDATE`(`patch_update: true`, `CREATE` 기본값 미주입), 본문 읽기 전 동시성 제한(`429`), 요청별 `SetReadDeadline` 및 `ReadTimeout(10s)`/`WriteTimeout(15s)`/`IdleTimeout(60s)`, 다중 NIC·볼륨 워크로드 부분 변경 단위 테스트.
4. **`ark-control-plane`:** 부가 서비스 핸들러 연결, 운영 K8s/KubeVirt Informer -> `BatchWatchdog` 실연결(`prevIP` 롤백 구간 보존 + `Lease` 내부 `resourceLastRev` 검증 + `RollingBackRuntime` 신규 IP 분리 관측 후 해제), `GhostDraftStore` 전체 스펙 다이제스트·2단계 소비·만료 인덱스 GC, `Lease` 내부 `HEAD`·리비전 대조 및 패치 병합, `WatchTopology` 구독자별 필터링, `KubeOVNTracer` 보수적 판정, 실 이벤트 기반 RPC 트레이스 `everystate conform` PR CI 통과.

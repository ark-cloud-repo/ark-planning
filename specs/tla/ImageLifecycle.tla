---- MODULE ImageLifecycle ----
EXTENDS Naturals, FiniteSets

CONSTANTS
    MaxUploadSlots,
    MaxChunks,
    MaxRedirectHops

VARIABLES
    allowPrivateLan,
    activeUploads,
    imgStatus,
    imgSource,
    imgUrlClass,
    urlHopCount,
    lastDialedClass,
    dvExists,
    dvSourceKind,
    dsReady,
    sessionToken,
    chunkSeq,
    acceptedChunks,
    cdiStreamOpen,
    activeClones,
    ctrlRecovering,
    cloneReserved,
    vmPhase,
    vmGitImage,
    vmLiveImage,
    vmClonerRole,
    secretExists,
    secretApproved,
    vmPendingSecret,
    vmGitSecretRef,
    vmLiveSecretRef,
    gitPlaintextSecret,
    deleteStartedRecovering

vars == <<
    allowPrivateLan,
    activeUploads,
    imgStatus,
    imgSource,
    imgUrlClass,
    urlHopCount,
    lastDialedClass,
    dvExists,
    dvSourceKind,
    dsReady,
    sessionToken,
    chunkSeq,
    acceptedChunks,
    cdiStreamOpen,
    activeClones,
    ctrlRecovering,
    cloneReserved,
    vmPhase,
    vmGitImage,
    vmLiveImage,
    vmClonerRole,
    secretExists,
    secretApproved,
    vmPendingSecret,
    vmGitSecretRef,
    vmLiveSecretRef,
    gitPlaintextSecret,
    deleteStartedRecovering
>>

Images == {"img1", "img2"}
Sessions == {"s1", "s2"}
VMs == {"vm1", "vm2"}
SecretVersions == {"v1", "v2"}

ImageStatuses == {
    "Absent",
    "PendingUpload",
    "Uploading",
    "Importing",
    "Ready",
    "Failed",
    "Deleting"
}

SourceTypes == {"None", "Upload", "URL", "OCI"}
DvSourceKinds == {"None", "Upload", "DirectHTTP"}
UrlClasses == {"None", "PublicHTTPS", "PrivateLAN", "MetadataOrClusterInternal"}
HopTargets == {"PublicHTTPS", "PrivateLAN", "MetadataOrClusterInternal"}
SessionTokens == {"None", "s1", "s2"}
VMPhases == {"Absent", "Committed", "Cloning", "Running"}
VMImageRefs == {"None", "img1", "img2"}
ClonerRoles == {"ApprovedController", "UnapprovedTenantSA"}
VMClonerStates == {"None", "ApprovedController", "UnapprovedTenantSA"}
SecretRefs == {"None", "v1", "v2"}

\* SecretVersionsFor bounds symmetric multi-version rotation to vm1 while vm2
\* exercises concurrent multi-VM CDI cloning and no-cloud-init VM launch.
SecretVersionsFor(v) ==
    IF v = "vm1" THEN {"v1", "v2"} ELSE {}

\* TokenFor binds deterministic opaque token IDs per image slot while
\* UploadImageChunk / CompleteImageUpload still quantify over all Sessions
\* to test cross-session token spoofing on every state.
TokenFor(i) ==
    IF i = "img1" THEN "s1" ELSE "s2"

UploadingImageSet ==
    {i \in Images : imgStatus[i] = "Uploading"}

CloningVMsFor(i) ==
    {v \in VMs : vmPhase[v] = "Cloning" /\ vmLiveImage[v] = i}

UrlTargetAllowed(uClass) ==
    /\ uClass \in {"PublicHTTPS", "PrivateLAN"}
    /\ (uClass = "PrivateLAN" => allowPrivateLan = TRUE)

Init ==
    /\ allowPrivateLan \in BOOLEAN
    /\ activeUploads = 0
    /\ imgStatus = [i \in Images |-> "Absent"]
    /\ imgSource = [i \in Images |-> "None"]
    /\ imgUrlClass = [i \in Images |-> "None"]
    /\ urlHopCount = [i \in Images |-> 0]
    /\ lastDialedClass = [i \in Images |-> "None"]
    /\ dvExists = [i \in Images |-> FALSE]
    /\ dvSourceKind = [i \in Images |-> "None"]
    /\ dsReady = [i \in Images |-> FALSE]
    /\ sessionToken = [i \in Images |-> "None"]
    /\ chunkSeq = [i \in Images |-> 0]
    /\ acceptedChunks = [i \in Images |-> {}]
    /\ cdiStreamOpen = [i \in Images |-> FALSE]
    /\ activeClones = [i \in Images |-> 0]
    /\ ctrlRecovering = FALSE
    /\ cloneReserved = [v \in VMs |-> "None"]
    /\ vmPhase = [v \in VMs |-> "Absent"]
    /\ vmGitImage = [v \in VMs |-> "None"]
    /\ vmLiveImage = [v \in VMs |-> "None"]
    /\ vmClonerRole = [v \in VMs |-> "None"]
    /\ secretExists = [v \in VMs |-> {}]
    /\ secretApproved = [v \in VMs |-> {}]
    /\ vmPendingSecret = [v \in VMs |-> "None"]
    /\ vmGitSecretRef = [v \in VMs |-> "None"]
    /\ vmLiveSecretRef = [v \in VMs |-> "None"]
    /\ gitPlaintextSecret = [v \in VMs |-> FALSE]
    /\ deleteStartedRecovering = [i \in Images |-> FALSE]

\* 1. Contract-First Chunked Upload (Finding #5):
\* 1a. ImageService.InitImageUpload: allocates source.upload DataVolume (immediate bind)
\* and mints a bounded upload_session_token with max_chunk_bytes.
InitImageUpload(i, s) ==
    /\ s = TokenFor(i)
    /\ imgStatus[i] = "Absent"
    /\ activeClones[i] = 0
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "PendingUpload"]
    /\ imgSource' = [imgSource EXCEPT ![i] = "Upload"]
    /\ imgUrlClass' = [imgUrlClass EXCEPT ![i] = "None"]
    /\ urlHopCount' = [urlHopCount EXCEPT ![i] = 0]
    /\ lastDialedClass' = [lastDialedClass EXCEPT ![i] = "None"]
    /\ dvExists' = [dvExists EXCEPT ![i] = TRUE]
    /\ dvSourceKind' = [dvSourceKind EXCEPT ![i] = "Upload"]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ sessionToken' = [sessionToken EXCEPT ![i] = s]
    /\ chunkSeq' = [chunkSeq EXCEPT ![i] = 0]
    /\ acceptedChunks' = [acceptedChunks EXCEPT ![i] = {}]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, activeClones, ctrlRecovering, cloneReserved,
        vmPhase, vmGitImage, vmLiveImage, vmClonerRole, secretExists, secretApproved,
        vmPendingSecret, vmGitSecretRef, vmLiveSecretRef, gitPlaintextSecret,
        deleteStartedRecovering
       >>

\* 1b. ImageService.UploadImageChunk: verifies session token, exact contiguous
\* sequence_number / byte_offset, and max_chunk_bytes cap; on chunk 0 acquires
\* upload slot, validates 36 KiB magic header & QCOW2 virtual size, and opens
\* io.Pipe() -> cdi-uploadproxy TLS stream.
UploadImageChunk(i, s, seq) ==
    /\ imgSource[i] = "Upload"
    /\ imgStatus[i] \in {"PendingUpload", "Uploading"}
    /\ sessionToken[i] = s
    /\ dvExists[i] = TRUE
    /\ dvSourceKind[i] = "Upload"
    /\ seq = chunkSeq[i]
    /\ chunkSeq[i] < MaxChunks
    /\ IF imgStatus[i] = "PendingUpload"
       THEN /\ activeUploads < MaxUploadSlots
            /\ activeUploads' = activeUploads + 1
            /\ imgStatus' = [imgStatus EXCEPT ![i] = "Uploading"]
            /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = TRUE]
       ELSE /\ cdiStreamOpen[i] = TRUE
            /\ UNCHANGED <<activeUploads, imgStatus, cdiStreamOpen>>
    /\ chunkSeq' = [chunkSeq EXCEPT ![i] = chunkSeq[i] + 1]
    /\ acceptedChunks' = [acceptedChunks EXCEPT ![i] = acceptedChunks[i] \cup {seq}]
    /\ UNCHANGED <<
        allowPrivateLan, imgSource, imgUrlClass, urlHopCount, lastDialedClass,
        dvExists, dvSourceKind, dsReady, sessionToken, activeClones, ctrlRecovering,
        cloneReserved, vmPhase, vmGitImage, vmLiveImage, vmClonerRole, secretExists,
        secretApproved, vmPendingSecret, vmGitSecretRef, vmLiveSecretRef,
        gitPlaintextSecret, deleteStartedRecovering
       >>

\* 1c. ImageService.CompleteImageUpload: verifies total_chunks / total_bytes / sha256,
\* closes PipeWriter, waits for CDI DataSource Ready, releases slot, and invalidates token.
CompleteImageUpload(i, s, totalChunks) ==
    /\ imgStatus[i] = "Uploading"
    /\ imgSource[i] = "Upload"
    /\ sessionToken[i] = s
    /\ cdiStreamOpen[i] = TRUE
    /\ dvExists[i] = TRUE
    /\ dvSourceKind[i] = "Upload"
    /\ chunkSeq[i] >= 1
    /\ totalChunks = chunkSeq[i]
    /\ activeUploads > 0
    /\ activeUploads' = activeUploads - 1
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Ready"]
    /\ dsReady' = [dsReady EXCEPT ![i] = TRUE]
    /\ sessionToken' = [sessionToken EXCEPT ![i] = "None"]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<
        allowPrivateLan, imgSource, imgUrlClass, urlHopCount, lastDialedClass,
        dvExists, dvSourceKind, chunkSeq, acceptedChunks, activeClones, ctrlRecovering,
        cloneReserved, vmPhase, vmGitImage, vmLiveImage, vmClonerRole, secretExists,
        secretApproved, vmPendingSecret, vmGitSecretRef, vmLiveSecretRef,
        gitPlaintextSecret, deleteStartedRecovering
       >>

\* 1d. ImageService.AbortImageUpload (or session expiry / magic-byte / checksum failure):
\* Cancels io.Pipe(), closes cdi-uploadproxy stream, invalidates token, and deletes partial DV/PVC.
AbortImageUpload(i) ==
    /\ imgSource[i] = "Upload"
    /\ imgStatus[i] \in {"PendingUpload", "Uploading"}
    /\ activeUploads' = IF imgStatus[i] = "Uploading" THEN activeUploads - 1 ELSE activeUploads
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Failed"]
    /\ dvExists' = [dvExists EXCEPT ![i] = FALSE]
    /\ dvSourceKind' = [dvSourceKind EXCEPT ![i] = "None"]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ sessionToken' = [sessionToken EXCEPT ![i] = "None"]
    /\ chunkSeq' = [chunkSeq EXCEPT ![i] = 0]
    /\ acceptedChunks' = [acceptedChunks EXCEPT ![i] = {}]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<
        allowPrivateLan, imgSource, imgUrlClass, urlHopCount, lastDialedClass,
        activeClones, ctrlRecovering, cloneReserved, vmPhase, vmGitImage, vmLiveImage,
        vmClonerRole, secretExists, secretApproved, vmPendingSecret, vmGitSecretRef,
        vmLiveSecretRef, gitPlaintextSecret, deleteStartedRecovering
       >>

\* 2. Control-Plane Pinned-IP URL Import via cdi-uploadproxy (Finding #4):
\* Never emits CDI source.http DataVolume! Downloads inside ark-control-plane
\* with custom CheckRedirect (<= MaxRedirectHops) + pinned-IP DialContext on every hop.
CreateImageFromUrl(i, initialClass) ==
    /\ imgStatus[i] = "Absent"
    /\ activeClones[i] = 0
    /\ initialClass \in HopTargets
    /\ UrlTargetAllowed(initialClass)
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Importing"]
    /\ imgSource' = [imgSource EXCEPT ![i] = "URL"]
    /\ imgUrlClass' = [imgUrlClass EXCEPT ![i] = initialClass]
    /\ urlHopCount' = [urlHopCount EXCEPT ![i] = 0]
    /\ lastDialedClass' = [lastDialedClass EXCEPT ![i] = "None"]
    /\ dvExists' = [dvExists EXCEPT ![i] = TRUE]
    /\ dvSourceKind' = [dvSourceKind EXCEPT ![i] = "Upload"]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ sessionToken' = [sessionToken EXCEPT ![i] = "None"]
    /\ chunkSeq' = [chunkSeq EXCEPT ![i] = 0]
    /\ acceptedChunks' = [acceptedChunks EXCEPT ![i] = {}]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, activeClones, ctrlRecovering, cloneReserved,
        vmPhase, vmGitImage, vmLiveImage, vmClonerRole, secretExists, secretApproved,
        vmPendingSecret, vmGitSecretRef, vmLiveSecretRef, gitPlaintextSecret,
        deleteStartedRecovering
       >>

\* Each connect or HTTP 30x redirect hop resolves live DNS (which may rebind!)
\* and enforces Tier 0 / Tier 1 policy BEFORE dialing the exact verified IP literal.
ConnectOrRedirectUrlHop(i, resolvedClass) ==
    /\ imgStatus[i] = "Importing"
    /\ imgSource[i] = "URL"
    /\ dvExists[i] = TRUE
    /\ dvSourceKind[i] = "Upload"
    /\ urlHopCount[i] < MaxRedirectHops
    /\ resolvedClass \in HopTargets
    /\ UrlTargetAllowed(resolvedClass)
    /\ urlHopCount' = [urlHopCount EXCEPT ![i] = urlHopCount[i] + 1]
    /\ lastDialedClass' = [lastDialedClass EXCEPT ![i] = resolvedClass]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = TRUE]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        dvExists, dvSourceKind, dsReady, sessionToken, chunkSeq, acceptedChunks,
        activeClones, ctrlRecovering, cloneReserved, vmPhase, vmGitImage, vmLiveImage,
        vmClonerRole, secretExists, secretApproved, vmPendingSecret, vmGitSecretRef,
        vmLiveSecretRef, gitPlaintextSecret, deleteStartedRecovering
       >>

CompleteUrlImport(i) ==
    /\ imgStatus[i] = "Importing"
    /\ imgSource[i] = "URL"
    /\ dvExists[i] = TRUE
    /\ dvSourceKind[i] = "Upload"
    /\ urlHopCount[i] >= 1
    /\ cdiStreamOpen[i] = TRUE
    /\ UrlTargetAllowed(lastDialedClass[i])
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Ready"]
    /\ dsReady' = [dsReady EXCEPT ![i] = TRUE]
    /\ urlHopCount' = [urlHopCount EXCEPT ![i] = 0]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgSource, imgUrlClass, lastDialedClass,
        dvExists, dvSourceKind, sessionToken, chunkSeq, acceptedChunks,
        activeClones, ctrlRecovering, cloneReserved, vmPhase, vmGitImage, vmLiveImage,
        vmClonerRole, secretExists, secretApproved, vmPendingSecret, vmGitSecretRef,
        vmLiveSecretRef, gitPlaintextSecret, deleteStartedRecovering
       >>

\* Redirect SSRF block, DNS-rebinding rejection, redirect limit exceeded, or upstream error:
\* Refuses dial, closes cdi-uploadproxy stream, and deletes partial DataVolume/PVC.
FailUrlImport(i) ==
    /\ imgStatus[i] = "Importing"
    /\ imgSource[i] = "URL"
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Failed"]
    /\ urlHopCount' = [urlHopCount EXCEPT ![i] = 0]
    /\ lastDialedClass' = [lastDialedClass EXCEPT ![i] = "None"]
    /\ dvExists' = [dvExists EXCEPT ![i] = FALSE]
    /\ dvSourceKind' = [dvSourceKind EXCEPT ![i] = "None"]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgSource, imgUrlClass, sessionToken,
        chunkSeq, acceptedChunks, activeClones, ctrlRecovering, cloneReserved,
        vmPhase, vmGitImage, vmLiveImage, vmClonerRole, secretExists, secretApproved,
        vmPendingSecret, vmGitSecretRef, vmLiveSecretRef, gitPlaintextSecret,
        deleteStartedRecovering
       >>

\* 3. OCI containerDisk Catalog Registration: instant Ready, no Golden PVC needed.
RegisterOciImage(i) ==
    /\ imgStatus[i] = "Absent"
    /\ activeClones[i] = 0
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Ready"]
    /\ imgSource' = [imgSource EXCEPT ![i] = "OCI"]
    /\ imgUrlClass' = [imgUrlClass EXCEPT ![i] = "None"]
    /\ urlHopCount' = [urlHopCount EXCEPT ![i] = 0]
    /\ lastDialedClass' = [lastDialedClass EXCEPT ![i] = "None"]
    /\ dvExists' = [dvExists EXCEPT ![i] = FALSE]
    /\ dvSourceKind' = [dvSourceKind EXCEPT ![i] = "None"]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ sessionToken' = [sessionToken EXCEPT ![i] = "None"]
    /\ chunkSeq' = [chunkSeq EXCEPT ![i] = 0]
    /\ acceptedChunks' = [acceptedChunks EXCEPT ![i] = {}]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, activeClones, ctrlRecovering, cloneReserved,
        vmPhase, vmGitImage, vmLiveImage, vmClonerRole, secretExists, secretApproved,
        vmPendingSecret, vmGitSecretRef, vmLiveSecretRef, gitPlaintextSecret,
        deleteStartedRecovering
       >>

\* 4. Least-Privilege CDI Clone RBAC (Finding #3) + Immutable Versioned cloud-init Secrets (Finding #7)
\*    + ImageCloneReservationLock 3-way ref / restart recovery (r2 #1):
ReserveClone(v, i) ==
    /\ ~ctrlRecovering
    /\ vmPhase[v] = "Absent"
    /\ cloneReserved[v] = "None"
    /\ vmGitImage[v] = "None"
    /\ vmLiveImage[v] = "None"
    /\ imgStatus[i] = "Ready"
    /\ cloneReserved' = [cloneReserved EXCEPT ![v] = i]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, activeClones,
        ctrlRecovering, vmPhase, vmGitImage, vmLiveImage, vmClonerRole,
        secretExists, secretApproved, vmPendingSecret, vmGitSecretRef,
        vmLiveSecretRef, gitPlaintextSecret, deleteStartedRecovering
       >>

AbortCloneReservation(v) ==
    /\ cloneReserved[v] # "None"
    /\ cloneReserved' = [cloneReserved EXCEPT ![v] = "None"]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, activeClones,
        ctrlRecovering, vmPhase, vmGitImage, vmLiveImage, vmClonerRole,
        secretExists, secretApproved, vmPendingSecret, vmGitSecretRef,
        vmLiveSecretRef, gitPlaintextSecret, deleteStartedRecovering
       >>

\* 4a. Prepare immutable Secret/<tenant>/<vm>-cloudinit-<ver> (immutable: true) BEFORE Git commit.
\* Never overwrites an existing version in place!
PrepareCloudInitSecret(v, ver) ==
    /\ ver \in SecretVersionsFor(v)
    /\ ver \notin secretExists[v]
    /\ vmPendingSecret[v] = "None"
    /\ secretExists' = [secretExists EXCEPT ![v] = secretExists[v] \cup {ver}]
    /\ vmPendingSecret' = [vmPendingSecret EXCEPT ![v] = ver]
    /\ gitPlaintextSecret' = [gitPlaintextSecret EXCEPT ![v] = FALSE]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, activeClones,
        ctrlRecovering, cloneReserved, vmPhase, vmGitImage, vmLiveImage,
        vmClonerRole, secretApproved, vmGitSecretRef, vmLiveSecretRef,
        deleteStartedRecovering
       >>

\* 4b. Commit VM create (atomically handing off cloneReserved -> vmGitImage) or cloud-init rotation.
\* Cross-namespace CDI DataSource clone requires role = "ApprovedController".
CommitVmCloudInit(v, i, role) ==
    /\ role \in ClonerRoles
    /\ vmPendingSecret[v] # "None"
    /\ LET ver == vmPendingSecret[v] IN
       /\ ver \in secretExists[v]
       /\ secretApproved' = [secretApproved EXCEPT ![v] = secretApproved[v] \cup {ver}]
       /\ vmGitSecretRef' = [vmGitSecretRef EXCEPT ![v] = ver]
       /\ vmPendingSecret' = [vmPendingSecret EXCEPT ![v] = "None"]
       /\ gitPlaintextSecret' = [gitPlaintextSecret EXCEPT ![v] = FALSE]
       /\ IF vmPhase[v] = "Absent"
          THEN /\ ~ctrlRecovering
               /\ cloneReserved[v] = i
               /\ vmGitImage[v] = "None"
               /\ vmLiveImage[v] = "None"
               /\ imgStatus[i] = "Ready"
               /\ cloneReserved' = [cloneReserved EXCEPT ![v] = "None"]
               /\ vmGitImage' = [vmGitImage EXCEPT ![v] = i]
               /\ IF imgSource[i] \in {"Upload", "URL"}
                  THEN /\ role = "ApprovedController"
                       /\ dsReady[i] = TRUE
                       /\ dvExists[i] = TRUE
                       /\ vmPhase' = [vmPhase EXCEPT ![v] = "Committed"]
                       /\ UNCHANGED <<vmLiveImage, vmLiveSecretRef, vmClonerRole, activeClones>>
                  ELSE /\ vmPhase' = [vmPhase EXCEPT ![v] = "Running"]
                       /\ vmLiveImage' = [vmLiveImage EXCEPT ![v] = i]
                       /\ vmLiveSecretRef' = [vmLiveSecretRef EXCEPT ![v] = ver]
                       /\ vmClonerRole' = [vmClonerRole EXCEPT ![v] = "None"]
                       /\ UNCHANGED activeClones
          ELSE /\ vmPhase[v] \in {"Committed", "Cloning", "Running"}
               /\ vmGitImage[v] = i
               /\ UNCHANGED <<cloneReserved, vmPhase, vmGitImage, vmLiveImage, vmClonerRole, vmLiveSecretRef, activeClones>>
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, secretExists,
        ctrlRecovering, deleteStartedRecovering
       >>

\* 4c. Git commit fails after PrepareCloudInitSecret: previous vmGitSecretRef and
\* vmLiveSecretRef remain completely untouched; unapproved secret awaits safe GC.
FailVmCloudInitCommit(v) ==
    /\ vmPendingSecret[v] # "None"
    /\ vmPendingSecret' = [vmPendingSecret EXCEPT ![v] = "None"]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, activeClones,
        ctrlRecovering, cloneReserved, vmPhase, vmGitImage, vmLiveImage,
        vmClonerRole, secretExists, secretApproved, vmGitSecretRef,
        vmLiveSecretRef, gitPlaintextSecret, deleteStartedRecovering
       >>

\* 4d. Flux reconciles & VM reboots onto newly committed vmGitSecretRef.
SyncVmLiveCloudInit(v) ==
    /\ vmPhase[v] \in {"Cloning", "Running"}
    /\ vmGitImage[v] # "None"
    /\ vmLiveSecretRef[v] # vmGitSecretRef[v]
    /\ vmLiveSecretRef' = [vmLiveSecretRef EXCEPT ![v] = vmGitSecretRef[v]]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, activeClones,
        ctrlRecovering, cloneReserved, vmPhase, vmGitImage, vmLiveImage,
        vmClonerRole, secretExists, secretApproved, vmPendingSecret,
        vmGitSecretRef, gitPlaintextSecret, deleteStartedRecovering
       >>

\* 4e. Garbage-collect ONLY unreferenced cloud-init Secret versions.
GcUnreferencedCloudInitSecret(v, ver) ==
    /\ ver \in secretExists[v]
    /\ ver # vmGitSecretRef[v]
    /\ ver # vmLiveSecretRef[v]
    /\ ver # vmPendingSecret[v]
    /\ secretExists' = [secretExists EXCEPT ![v] = secretExists[v] \ {ver}]
    /\ secretApproved' = [secretApproved EXCEPT ![v] = secretApproved[v] \ {ver}]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, activeClones,
        ctrlRecovering, cloneReserved, vmPhase, vmGitImage, vmLiveImage,
        vmClonerRole, vmPendingSecret, vmGitSecretRef, vmLiveSecretRef,
        gitPlaintextSecret, deleteStartedRecovering
       >>

\* 4f. Launch VM from catalog without cloud-init (atomically handing off cloneReserved -> vmGitImage).
LaunchVmWithoutCloudInit(v, i, role) ==
    /\ role \in ClonerRoles
    /\ ~ctrlRecovering
    /\ vmPhase[v] = "Absent"
    /\ vmPendingSecret[v] = "None"
    /\ cloneReserved[v] = i
    /\ vmGitImage[v] = "None"
    /\ vmLiveImage[v] = "None"
    /\ imgStatus[i] = "Ready"
    /\ cloneReserved' = [cloneReserved EXCEPT ![v] = "None"]
    /\ vmGitImage' = [vmGitImage EXCEPT ![v] = i]
    /\ vmGitSecretRef' = [vmGitSecretRef EXCEPT ![v] = "None"]
    /\ vmLiveSecretRef' = [vmLiveSecretRef EXCEPT ![v] = "None"]
    /\ gitPlaintextSecret' = [gitPlaintextSecret EXCEPT ![v] = FALSE]
    /\ IF imgSource[i] \in {"Upload", "URL"}
       THEN /\ role = "ApprovedController"
            /\ dsReady[i] = TRUE
            /\ dvExists[i] = TRUE
            /\ vmPhase' = [vmPhase EXCEPT ![v] = "Committed"]
            /\ UNCHANGED <<vmLiveImage, vmClonerRole, activeClones>>
       ELSE /\ vmPhase' = [vmPhase EXCEPT ![v] = "Running"]
            /\ vmLiveImage' = [vmLiveImage EXCEPT ![v] = i]
            /\ vmClonerRole' = [vmClonerRole EXCEPT ![v] = "None"]
            /\ UNCHANGED activeClones
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, secretExists,
        secretApproved, vmPendingSecret, ctrlRecovering, deleteStartedRecovering
       >>

StartLiveVmClone(v, role) ==
    /\ role \in ClonerRoles
    /\ vmPhase[v] = "Committed"
    /\ vmGitImage[v] \in Images
    /\ LET i == vmGitImage[v] IN
       /\ imgSource[i] \in {"Upload", "URL"}
       /\ role = "ApprovedController"
       /\ imgStatus[i] = "Ready"
       /\ dsReady[i] = TRUE
       /\ dvExists[i] = TRUE
       /\ vmPhase' = [vmPhase EXCEPT ![v] = "Cloning"]
       /\ vmLiveImage' = [vmLiveImage EXCEPT ![v] = i]
       /\ vmClonerRole' = [vmClonerRole EXCEPT ![v] = role]
       /\ vmLiveSecretRef' = [vmLiveSecretRef EXCEPT ![v] = vmGitSecretRef[v]]
       /\ activeClones' = [activeClones EXCEPT ![i] = activeClones[i] + 1]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, ctrlRecovering,
        cloneReserved, vmGitImage, secretExists, secretApproved,
        vmPendingSecret, vmGitSecretRef, gitPlaintextSecret,
        deleteStartedRecovering
       >>

FinishVmClone(v) ==
    /\ vmPhase[v] = "Cloning"
    /\ LET i == vmLiveImage[v] IN
       /\ i \in Images
       /\ activeClones[i] > 0
       /\ activeClones' = [activeClones EXCEPT ![i] = activeClones[i] - 1]
       /\ vmPhase' = [vmPhase EXCEPT ![v] = "Running"]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, ctrlRecovering,
        cloneReserved, vmGitImage, vmLiveImage, vmClonerRole, secretExists,
        secretApproved, vmPendingSecret, vmGitSecretRef, vmLiveSecretRef,
        gitPlaintextSecret, deleteStartedRecovering
       >>

DeleteVmFromGit(v) ==
    /\ vmGitImage[v] # "None"
    /\ vmGitImage' = [vmGitImage EXCEPT ![v] = "None"]
    /\ vmGitSecretRef' = [vmGitSecretRef EXCEPT ![v] = "None"]
    /\ vmPendingSecret' = [vmPendingSecret EXCEPT ![v] = "None"]
    /\ vmPhase' = IF vmLiveImage[v] = "None" THEN [vmPhase EXCEPT ![v] = "Absent"] ELSE vmPhase
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, activeClones,
        ctrlRecovering, cloneReserved, vmLiveImage, vmClonerRole, secretExists,
        secretApproved, vmLiveSecretRef, gitPlaintextSecret,
        deleteStartedRecovering
       >>

PruneLiveVm(v) ==
    /\ vmGitImage[v] = "None"
    /\ vmLiveImage[v] # "None"
    /\ LET i == vmLiveImage[v] IN
       /\ activeClones' =
            IF vmPhase[v] = "Cloning" /\ i \in Images
            THEN [activeClones EXCEPT ![i] = activeClones[i] - 1]
            ELSE activeClones
    /\ vmPhase' = [vmPhase EXCEPT ![v] = "Absent"]
    /\ vmLiveImage' = [vmLiveImage EXCEPT ![v] = "None"]
    /\ vmClonerRole' = [vmClonerRole EXCEPT ![v] = "None"]
    /\ vmLiveSecretRef' = [vmLiveSecretRef EXCEPT ![v] = "None"]
    /\ gitPlaintextSecret' = [gitPlaintextSecret EXCEPT ![v] = FALSE]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, ctrlRecovering,
        cloneReserved, vmGitImage, secretExists, secretApproved,
        vmPendingSecret, vmGitSecretRef, deleteStartedRecovering
       >>

RestartControlPlane ==
    /\ ~ctrlRecovering
    /\ ((\E i \in Images : imgStatus[i] \in {"Ready", "Failed", "Deleting"})
        \/ (\E v \in VMs : cloneReserved[v] # "None" \/ vmGitImage[v] # "None" \/ vmLiveImage[v] # "None"))
    /\ ctrlRecovering' = TRUE
    /\ cloneReserved' = [v \in VMs |-> "None"]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, activeClones,
        vmPhase, vmGitImage, vmLiveImage, vmClonerRole, secretExists,
        secretApproved, vmPendingSecret, vmGitSecretRef, vmLiveSecretRef,
        gitPlaintextSecret, deleteStartedRecovering
       >>

CompleteRestartRecovery ==
    /\ ctrlRecovering = TRUE
    /\ ctrlRecovering' = FALSE
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass,
        urlHopCount, lastDialedClass, dvExists, dvSourceKind, dsReady,
        sessionToken, chunkSeq, acceptedChunks, cdiStreamOpen, activeClones,
        cloneReserved, vmPhase, vmGitImage, vmLiveImage, vmClonerRole,
        secretExists, secretApproved, vmPendingSecret, vmGitSecretRef,
        vmLiveSecretRef, gitPlaintextSecret, deleteStartedRecovering
       >>

\* 5. Safe DeleteImage: refused during recovery or while reservations, Git refs, live refs, active clones, or streams exist.
BeginDeleteImage(i) ==
    /\ ~ctrlRecovering
    /\ imgStatus[i] \in {"Ready", "Failed"}
    /\ activeClones[i] = 0
    /\ cdiStreamOpen[i] = FALSE
    /\ (\A v \in VMs : cloneReserved[v] # i)
    /\ (\A v \in VMs : vmGitImage[v] # i)
    /\ (\A v \in VMs : vmLiveImage[v] # i)
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Deleting"]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ deleteStartedRecovering' = [deleteStartedRecovering EXCEPT ![i] = ctrlRecovering]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, imgSource, imgUrlClass, urlHopCount,
        lastDialedClass, dvExists, dvSourceKind, sessionToken, chunkSeq,
        acceptedChunks, cdiStreamOpen, activeClones, ctrlRecovering,
        cloneReserved, vmPhase, vmGitImage, vmLiveImage, vmClonerRole,
        secretExists, secretApproved, vmPendingSecret, vmGitSecretRef,
        vmLiveSecretRef, gitPlaintextSecret
       >>

FinalizeDeleteImage(i) ==
    /\ imgStatus[i] = "Deleting"
    /\ activeClones[i] = 0
    /\ (\A v \in VMs : cloneReserved[v] # i)
    /\ (\A v \in VMs : vmGitImage[v] # i)
    /\ (\A v \in VMs : vmLiveImage[v] # i)
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Absent"]
    /\ imgSource' = [imgSource EXCEPT ![i] = "None"]
    /\ imgUrlClass' = [imgUrlClass EXCEPT ![i] = "None"]
    /\ urlHopCount' = [urlHopCount EXCEPT ![i] = 0]
    /\ lastDialedClass' = [lastDialedClass EXCEPT ![i] = "None"]
    /\ dvExists' = [dvExists EXCEPT ![i] = FALSE]
    /\ dvSourceKind' = [dvSourceKind EXCEPT ![i] = "None"]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ sessionToken' = [sessionToken EXCEPT ![i] = "None"]
    /\ chunkSeq' = [chunkSeq EXCEPT ![i] = 0]
    /\ acceptedChunks' = [acceptedChunks EXCEPT ![i] = {}]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ deleteStartedRecovering' = [deleteStartedRecovering EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<
        allowPrivateLan, activeUploads, activeClones, ctrlRecovering,
        cloneReserved, vmPhase, vmGitImage, vmLiveImage, vmClonerRole,
        secretExists, secretApproved, vmPendingSecret, vmGitSecretRef,
        vmLiveSecretRef, gitPlaintextSecret
       >>

Next ==
    \/ \E i \in Images, s \in Sessions : InitImageUpload(i, s)
    \/ \E i \in Images, s \in Sessions, seq \in 0..(MaxChunks - 1) : UploadImageChunk(i, s, seq)
    \/ \E i \in Images, s \in Sessions, tot \in 1..MaxChunks : CompleteImageUpload(i, s, tot)
    \/ \E i \in Images : AbortImageUpload(i)
    \/ \E i \in Images, u \in HopTargets : CreateImageFromUrl(i, u)
    \/ \E i \in Images, u \in HopTargets : ConnectOrRedirectUrlHop(i, u)
    \/ \E i \in Images : CompleteUrlImport(i)
    \/ \E i \in Images : FailUrlImport(i)
    \/ \E i \in Images : RegisterOciImage(i)
    \/ \E v \in VMs, i \in Images : ReserveClone(v, i)
    \/ \E v \in VMs : AbortCloneReservation(v)
    \/ \E v \in VMs, ver \in SecretVersions : PrepareCloudInitSecret(v, ver)
    \/ \E v \in VMs, i \in Images, r \in ClonerRoles : CommitVmCloudInit(v, i, r)
    \/ \E v \in VMs : FailVmCloudInitCommit(v)
    \/ \E v \in VMs : SyncVmLiveCloudInit(v)
    \/ \E v \in VMs, ver \in SecretVersions : GcUnreferencedCloudInitSecret(v, ver)
    \/ \E v \in VMs, i \in Images, r \in ClonerRoles : LaunchVmWithoutCloudInit(v, i, r)
    \/ \E v \in VMs, r \in ClonerRoles : StartLiveVmClone(v, r)
    \/ \E v \in VMs : FinishVmClone(v)
    \/ \E v \in VMs : DeleteVmFromGit(v)
    \/ \E v \in VMs : PruneLiveVm(v)
    \/ RestartControlPlane
    \/ CompleteRestartRecovery
    \/ \E i \in Images : BeginDeleteImage(i)
    \/ \E i \in Images : FinalizeDeleteImage(i)

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---

TypeOK ==
    /\ allowPrivateLan \in BOOLEAN
    /\ activeUploads \in 0..MaxUploadSlots
    /\ imgStatus \in [Images -> ImageStatuses]
    /\ imgSource \in [Images -> SourceTypes]
    /\ imgUrlClass \in [Images -> UrlClasses]
    /\ urlHopCount \in [Images -> 0..MaxRedirectHops]
    /\ lastDialedClass \in [Images -> UrlClasses]
    /\ dvExists \in [Images -> BOOLEAN]
    /\ dvSourceKind \in [Images -> DvSourceKinds]
    /\ dsReady \in [Images -> BOOLEAN]
    /\ sessionToken \in [Images -> SessionTokens]
    /\ chunkSeq \in [Images -> 0..MaxChunks]
    /\ acceptedChunks \in [Images -> SUBSET (0..(MaxChunks - 1))]
    /\ cdiStreamOpen \in [Images -> BOOLEAN]
    /\ activeClones \in [Images -> 0..Cardinality(VMs)]
    /\ ctrlRecovering \in BOOLEAN
    /\ cloneReserved \in [VMs -> VMImageRefs]
    /\ vmPhase \in [VMs -> VMPhases]
    /\ vmGitImage \in [VMs -> VMImageRefs]
    /\ vmLiveImage \in [VMs -> VMImageRefs]
    /\ vmClonerRole \in [VMs -> VMClonerStates]
    /\ secretExists \in [VMs -> SUBSET SecretVersions]
    /\ secretApproved \in [VMs -> SUBSET SecretVersions]
    /\ vmPendingSecret \in [VMs -> SecretRefs]
    /\ vmGitSecretRef \in [VMs -> SecretRefs]
    /\ vmLiveSecretRef \in [VMs -> SecretRefs]
    /\ gitPlaintextSecret \in [VMs -> BOOLEAN]
    /\ deleteStartedRecovering \in [Images -> BOOLEAN]

UploadConcurrencyBounded ==
    /\ activeUploads <= MaxUploadSlots
    /\ activeUploads = Cardinality(UploadingImageSet)

\* Finding #5: Chunks are strictly contiguous 0..k-1, bounded by MaxChunks,
\* bound to an active session token during upload, and token is invalidated after completion/abort.
OrderedBoundedChunkUpload ==
    \A i \in Images :
        /\ chunkSeq[i] <= MaxChunks
        /\ Cardinality(acceptedChunks[i]) = chunkSeq[i]
        /\ acceptedChunks[i] = (IF chunkSeq[i] = 0 THEN {} ELSE 0..(chunkSeq[i] - 1))
        /\ (imgStatus[i] = "Uploading" =>
                /\ chunkSeq[i] >= 1
                /\ sessionToken[i] # "None"
                /\ cdiStreamOpen[i] = TRUE)
        /\ (imgStatus[i] \in {"Absent", "Ready", "Failed", "Deleting"} =>
                sessionToken[i] = "None")

\* Finding #4: Every URL hop and pinned-IP dial rejects Tier 0 (Metadata/ClusterInternal)
\* and unauthorized PrivateLAN, and CDI never receives a direct source.http DataVolume.
NoBlockedTargetEverDialed ==
    \A i \in Images :
        /\ imgUrlClass[i] # "MetadataOrClusterInternal"
        /\ (imgUrlClass[i] = "PrivateLAN" => allowPrivateLan = TRUE)
        /\ lastDialedClass[i] # "MetadataOrClusterInternal"
        /\ (lastDialedClass[i] = "PrivateLAN" => allowPrivateLan = TRUE)
        /\ urlHopCount[i] <= MaxRedirectHops
        /\ dvSourceKind[i] # "DirectHTTP"

\* Finding #3: Only the 3 approved controller ServiceAccounts may clone ark-images DataSources.
LeastPrivilegeCloneRBAC ==
    \A v \in VMs :
        /\ vmClonerRole[v] # "UnapprovedTenantSA"
        /\ (vmPhase[v] = "Cloning" => vmClonerRole[v] = "ApprovedController")

VMNeverClonesUnreadyImage ==
    \A v \in VMs :
        (vmPhase[v] = "Cloning") =>
            /\ vmLiveImage[v] \in Images
            /\ LET i == vmLiveImage[v] IN
               /\ imgStatus[i] = "Ready"
               /\ imgSource[i] \in {"Upload", "URL"}
               /\ dvExists[i] = TRUE
               /\ dsReady[i] = TRUE

ActiveCloneCountExact ==
    \A i \in Images :
        activeClones[i] = Cardinality(CloningVMsFor(i))

NoDeleteDuringActiveClone ==
    \A i \in Images :
        (imgStatus[i] \in {"Deleting", "Absent"}) =>
            /\ activeClones[i] = 0
            /\ (\A v \in VMs : cloneReserved[v] # i /\ vmGitImage[v] # i /\ vmLiveImage[v] # i)

ReservationRequiresReadyImage ==
    \A v \in VMs :
        (cloneReserved[v] \in Images) =>
            /\ imgStatus[cloneReserved[v]] = "Ready"
            /\ ~ctrlRecovering

CommittedVmImageExists ==
    \A v \in VMs :
        (vmPhase[v] = "Committed" /\ vmGitImage[v] \in Images /\ imgSource[vmGitImage[v]] \in {"Upload", "URL"}) =>
            /\ imgStatus[vmGitImage[v]] = "Ready"
            /\ dvExists[vmGitImage[v]] = TRUE
            /\ dsReady[vmGitImage[v]] = TRUE

NoDeleteStartedDuringRecovery ==
    \A i \in Images :
        deleteStartedRecovering[i] = FALSE

\* Finding #7a: Neither Git nor live VM ever points to an uncommitted/unapproved Secret version.
NoUnapprovedCloudInitExposed ==
    \A v \in VMs :
        /\ secretApproved[v] \subseteq secretExists[v]
        /\ (vmGitSecretRef[v] # "None" => vmGitSecretRef[v] \in secretApproved[v])
        /\ (vmLiveSecretRef[v] # "None" => vmLiveSecretRef[v] \in secretApproved[v])

\* Finding #7b: GC never deletes a Secret version still referenced by Git, live VM, or pending commit.
NoReferencedSecretDeleted ==
    \A v \in VMs :
        /\ (vmGitSecretRef[v] # "None" => vmGitSecretRef[v] \in secretExists[v])
        /\ (vmLiveSecretRef[v] # "None" => vmLiveSecretRef[v] \in secretExists[v])
        /\ (vmPendingSecret[v] # "None" => vmPendingSecret[v] \in secretExists[v])

\* Finding #7c: Zero plaintext/hash cloud-init in state.git; absent VMs hold no active references.
NoPlaintextCloudInitInGit ==
    \A v \in VMs :
        /\ gitPlaintextSecret[v] = FALSE
        /\ (vmPhase[v] = "Absent" =>
                /\ vmGitSecretRef[v] = "None"
                /\ vmLiveSecretRef[v] = "None"
                /\ vmGitImage[v] = "None"
                /\ vmLiveImage[v] = "None")

NoOrphanUploadOrFailedVolumes ==
    \A i \in Images :
        /\ (imgStatus[i] \in {"Absent", "Failed"} =>
                (dvExists[i] = FALSE /\ dvSourceKind[i] = "None" /\ dsReady[i] = FALSE /\ cdiStreamOpen[i] = FALSE))
        /\ (imgSource[i] = "OCI" =>
                (dvExists[i] = FALSE /\ dvSourceKind[i] = "None" /\ dsReady[i] = FALSE /\ cdiStreamOpen[i] = FALSE))
        /\ (imgStatus[i] \notin {"Uploading", "Importing"} => cdiStreamOpen[i] = FALSE)

ReadyGoldenImageHasDataSource ==
    \A i \in Images :
        (imgStatus[i] = "Ready" /\ imgSource[i] \in {"Upload", "URL"}) =>
            (dvExists[i] = TRUE /\ dvSourceKind[i] = "Upload" /\ dsReady[i] = TRUE)

====

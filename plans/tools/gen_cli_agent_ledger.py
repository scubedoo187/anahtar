#!/usr/bin/env python3
"""Generate plans/cli-agent-ledger.html. Edit TASKS/STATUS/LOG below, then run this script."""
import html
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2]
OUT = ROOT / "plans" / "cli-agent-ledger.html"
CSS = (ROOT / "plans" / "tools" / "ledger.css").read_text()

LANES = {
    "A": ("휴지통", "#dc6b26"),
    "B": ("CLI 배포", "#2563eb"),
    "C": ("에이전트 접근", "#7c3aed"),
    "D": ("마무리", "#6b7280"),
    "E": ("CLI 세션", "#0d9488"),
}

# id, title, lane, deps, description, done criterion
TASKS = [
    ("T1", "휴지통 비우기 (Rust)", "A", [], "anahtar-core: empty_recycle_bin + 휴지통 안 항목 완전 삭제 경로, anahtar-app·FFI 노출, 테스트", "cargo test 통과, 비운 뒤 항목·그룹 수 검증"),
    ("T2", "완전 삭제·비우기 (앱)", "A", ["T1"], "휴지통 안 항목 삭제 = 완전 삭제(강한 확인), 휴지통 폴더에 「휴지통 비우기」(개수 확인) (D14)", "테스트 금고에서 완전 삭제·비우기 확인"),
    ("T3", "CLI를 앱에 포함", "B", [], "build-app.sh가 anahtar-cli 릴리스를 Contents/Helpers/anahtar로 넣음, preflight가 실행 확인 (D1)", "번들 안 anahtar --version 성공"),
    ("T4", "CLI 설치기 (앱)", "B", ["T3"], "심볼릭 링크 설치·제거·상태: /usr/local/bin → 관리자 암호 → ~/.local/bin, 남의 파일은 건드리지 않음 (D2, D3)", "임시 경로로 설치·제거 하네스 통과"),
    ("T5", "설정 › 명령줄, 첫 실행 카드", "B", ["T4"], "설정 › 일반 「명령줄」 섹션, 잠금 화면의 닫을 수 있는 설치 카드 (D4)", "실앱에서 설치 버튼 → anahtar 실행됨"),
    ("T6", "install.sh", "B", ["T3"], "앱 복사 + CLI 링크 한 줄 설치, --no-cli·--prefix (D5)", "임시 prefix로 설치 후 실행 확인"),
    ("T7", "에이전트 소켓 서버 (앱)", "C", [], "잠금 해제 동안만 Unix 소켓, 0600, 요청 크기·시간 제한, 피어 pid와 프로세스 사슬 (D6, D7, 프로토콜 v1)", "하네스: status 응답, 잠그면 소켓 사라짐"),
    ("T8", "승인창·허용 범위 (앱)", "C", ["T7"], "승인창(거부/한 번/10분), 동시 1건, 120초 제한, 잠금 시 허용 초기화, 설정 스위치 (D8, D9, D10)", "실앱에서 read 승인·거부·10분 허용 확인"),
    ("T9", "CLI status·read·run", "C", [], "프로토콜 v1 클라이언트, 종료 코드, --json, --wait, run 출력 가리기 (D11–D13)", "가짜 서버 대상 cargo test 통과"),
    ("T10", "CLI ↔ 앱 종단 확인", "C", ["T8", "T9"], "실제 앱과 CLI로 status/read/run 전 경로, 잠금·거부·없음·모호 오류", "실앱 시나리오 전부 통과"),
    ("T11", "문서", "D", ["T2", "T5", "T6", "T10"], "README 설치 절 갱신, docs/cli-agent-access.md, threat-model, 테스터 가이드 (D15)", "문구 검사 통과, 문서 명령 실제 실행"),
    ("T12", "통합 검증·배포", "D", ["T11"], "preflight 전체, dist 빌드, /Applications 설치, 실앱 확인, 원장 기록", "preflight 통과 + 실앱 확인"),
    ("T13", "세션 프로세스·unlock/lock", "E", ["T12"], "anahtar unlock(암호 1회)·lock, 백그라운드 세션, 만료 기본 4시간, 파일 변경 시 다시 열기 (S1, S2, S4, S8)", "unlock → 만료·lock·SIGTERM으로 종료 확인"),
    ("T14", "세션 소켓·참조 해석", "E", ["T13"], "session.sock 0600·uid 확인, 프로토콜 v1, Rust 참조 해석(앱과 같은 규칙) (S5, S6)", "cargo test: 해석·없음·모호·빈 필드·다른 uid 거절"),
    ("T15", "read/run 경로 선택·status", "E", ["T14"], "세션 있으면 세션, 없으면 앱 승인. --via, status에 세션 남은 시간 (S3)", "세션/앱 양쪽 경로 실행 확인"),
    ("T16", "만료 설정 (config·앱)", "E", ["T12"], "config session_ttl_minutes(set session-ttl 4h), 설정 › 명령줄에 만료 시간 선택 (S2)", "config 왕복 + 앱에서 바꾼 값이 CLI에 반영"),
    ("T17", "문서·검증·배포", "E", ["T15", "T16"], "README·cli-agent-access·위협 모델(S7), preflight, 설치, 실제 확인", "preflight 통과 + 설치본으로 unlock→read→lock"),
]

DECISIONS = [
    ("D1", "CLI 위치", "Anahtar.app/Contents/Helpers/anahtar — 앱과 함께 업데이트"),
    ("D2", "PATH 연결", "/usr/local/bin → (권한 없으면) 관리자 암호 → (거절 시) ~/.local/bin + PATH 한 줄 안내. 셸 설정 파일은 고치지 않음"),
    ("D3", "링크 소유", "Anahtar.app을 가리키는 링크만 설치·제거. 다른 anahtar 파일은 알리기만 함"),
    ("D4", "설치 화면", "설정 › 일반 「명령줄」 + 잠금 화면 설치 카드(닫기 가능)"),
    ("D5", "스크립트 설치", "scripts/install.sh — 앱 복사 + CLI 링크, --no-cli·--prefix"),
    ("D6", "에이전트 통신", "~/Library/Application Support/Anahtar/agent.sock (0600), 잠금 해제 동안만"),
    ("D7", "요청자 표시", "피어 pid로 프로세스 사슬(최대 4단계)을 승인창에 표시"),
    ("D8", "승인", "한 번에 1건. 거부 / 한 번 / 10분(같은 항목·필드·요청 프로그램). 잠그면 초기화"),
    ("D9", "설정", "「명령줄 요청 허용」 기본 켜짐. 끄면 소켓 없음 → disabled"),
    ("D10", "참조 형식", "anahtar://폴더/제목/필드 또는 anahtar://항목ID/필드. 필드: password·username·url·notes·totp"),
    ("D11", "명령", "status · read · run --env NAME=참조 -- 명령. --json, --wait, 입력 대기 없음"),
    ("D12", "가리기", "run은 자식 출력에서 비밀값을 <concealed by anahtar>로 바꿈. --no-mask로 끔"),
    ("D13", "종료 코드", "0 성공·1 오류·2 사용법·3 앱 없음·4 잠김·5 거부·6 없음·7 모호·8 사용 중·9 꺼짐"),
    ("D14", "완전 삭제", "휴지통 안 항목 삭제 = 완전 삭제(되돌릴 수 없음 확인). 휴지통 폴더에 「휴지통 비우기」"),
    ("D15", "에이전트 문서", "docs/cli-agent-access.md — run 우선, read는 필요할 때만"),
]

# id -> (state, note)   state: todo | doing | done
STATUS = {t[0]: ("todo", "") for t in TASKS}
STATUS.update({
    "T1": ("done", "<code>666107e</code>"), "T2": ("done", "<code>e857cbf</code>"), "T3": ("done", "<code>af4a6d7</code>"), "T4": ("done", "<code>e963944</code>, <code>a57912f</code>"),
    "T5": ("done", "<code>a57912f</code>"), "T6": ("done", "<code>3cc3283</code>"),
    "T7": ("done", "<code>48467d4</code>"), "T8": ("done", "<code>48467d4</code>"),
    "T9": ("done", "<code>f04867f</code>"), "T10": ("done", "<code>2959eed</code>"),
    "T11": ("done", "<code>d12f99c</code>"),
    "T13": ("done", "<code>1f47504</code>"), "T14": ("done", "<code>1f47504</code>"), "T15": ("done", "<code>1f47504</code>"),
    "T16": ("done", "<code>1f47504</code>, <code>76493a5</code>"), "T17": ("done", "문서·설치"),
    "T12": ("done", "<code>4bf4abc</code>, <code>30dd356</code>, <code>bdbbfc9</code>"),
})

LOG = [
    ("계획", "2026-12-15 사용자 승인(「모두 원장에 정리하고 자율주행」). 설계 원문 plans/cli-install-and-agent-access.md"),
    ("실행 시작", "worktree 3개(lane/trash · lane/cli · lane/agent)에서 레인별 서브에이전트 동시 진행. 레인 안에서는 DAG 순서대로, 병합과 T11·T12는 메인"),
    ("레인 C 완료", "T7–T10 병합(<code>b1a7484</code>, 충돌 6파일 모두 양쪽 유지). 디버그 앱 종단 시나리오 22건 통과: 잠김 4·승인·거부 5·10분 허용·사용 중 8·없음 6·모호 7·잘못된 참조 2·run 가리기와 자식 종료 코드·꺼짐 9·잠그면 소켓 제거·--wait·120초 시간 초과. 미확인: 종료 코드 3(실제 앱이 떠 있어 단위 테스트로만), totp(테스트 금고에 없음). 설계 조정: 10분 허용은 가장 가까운 비셸 프로그램 기준, 제목만 참조 허용, 꺼짐 표시 파일, 승인창 Return 기본값 없음"),
    ("2차 완료", "레인 E 병합(<code>99fc308</code>). scripts/session-e2e.sh 28건을 디버그 CLI와 배포본 내장 CLI 양쪽에서 통과(틀린 암호, unlock 경고, 0600/0700, status, 제목·경로·ID 읽기, 모호 7·없음 6·잘못된 참조 2, run 가리기, --via app, 금고 수정 후 다시 열기, 재unlock 교체, lock, 만료·SIGTERM 시 소켓 제거). preflight 통과·경고 0. README·위협 모델에 세션 절 추가. 미확인: 설정의 세션 길이 선택 칸을 실앱에서 직접 조작(같은 명령을 임시 HOME으로 실행해 확인), Linux 컴파일"),
    ("2차 범위 승인", "2026-12-15 사용자: 앱 없이 쓰는 CLI 세션(2번 방식), 만료 시간 기본값 + 설정·config에서 변경. 기본 4시간 결정. 설계 S1–S8은 설계 문서 「Phase 2」"),
    ("실사용 중 고친 결함", "승인 전에 「없음·여러 개·빈 필드」를 알려 줘 승인 없이 금고 구성을 알아낼 수 있었음 → 모든 요청에 승인창 먼저(<code>bdbbfc9</code>). 실제 금고에서 거부 5 → 허용 후 6 확인"),
    ("통합 검증 중 고친 결함", "① 배포 빌드에서 에이전트 하네스가 SIGPIPE(141)로 간헐 종료(40회 중 11회). 같은 경로가 앱 두 개가 떠 있을 때 실제 앱을 죽일 수 있어 서버 시작 시 SIGPIPE 무시 + 확인용 소켓에도 방지 설정 → 60/60 통과(<code>4bf4abc</code>) ② Claude Code 실행 파일 이름이 버전 번호라 승인창 제목이 「“2.1.345”에서…」로 표시 → 이름으로 읽히는 상위 폴더(claude)를 표시(<code>30dd356</code>)"),
    ("배포본 실확인", "dist 앱 + 앱 안 CLI, 임시 소켓·테스트 금고 사본: 잠김 4 → 잠금 해제 후 status 0, 소켓 0600, 승인창에 항목·필드·프로그램 사슬·위치 표시, 이번만 허용 → 값 반환, 거부 → 5, run 가리기·자식 종료 코드 3 유지, 승인창 제목 「claude」"),
    ("설치", "scripts/install.sh --yes로 /Applications 교체 + /usr/local/bin/anahtar 링크. 새 셸에서 anahtar --version, anahtar status(잠김 4) 확인"),
    ("미확인", "관리자 암호 창·sudo 경로(이 Mac은 /usr/local/bin 쓰기 가능), 종료 코드 3 실환경(단위 테스트만), totp 참조(테스트 금고에 없음), 강제 종료(SIGTERM) 시 남는 소켓 파일은 다음 잠금 해제 때 교체됨"),
    ("병합 검증", "세 레인 병합 후 alpha-preflight 통과, 경고 0, 하네스 12개(설치기 6·에이전트 7 포함)"),
    ("레인 B 완료", "T3–T6 병합. preflight 통과(설치기 하네스 6건, 번들 CLI --version). 실앱: 임시 링크 폴더로 잠금 화면 카드 설치·설정 제거·남의 파일 충돌 보고 확인. install.sh는 임시 경로에서 bash 3.2·5로 확인. 미확인: 관리자 암호 창·sudo(이 Mac은 /usr/local/bin에 쓰기 가능), 실제 /Applications 설치. 결정: /usr/local/bin에 남의 anahtar가 있으면 ~/.local/bin으로 우회하지 않고 멈춰 알림"),
    ("레인 A 완료", "T1·T2 병합(<code>678f074</code>). 휴지통 없음·빈 휴지통은 저장하지 않고 오류로 돌려줌(불필요한 백업 방지). 테스트 금고 실앱: 휴지통 이동 → 완전 삭제 → 2건 비우기, 빈 휴지통에서 버튼 비활성 확인. 새 테스트 2건(core·FFI)"),
]


def esc(s):
    return html.escape(s, quote=False)


def waves():
    w = {}
    for tid, _, _, deps, *_ in TASKS:
        w[tid] = 0 if not deps else 1 + max(w[d] for d in deps)
    return w


def svg():
    w = waves()
    cols = {}
    for t in TASKS:
        cols.setdefault(w[t[0]], []).append(t)
    pos = {}
    lane_order = {k: i for i, k in enumerate(LANES)}
    for c, ts in cols.items():
        ts.sort(key=lambda t: (lane_order[t[2]], t[0]))
        for r, t in enumerate(ts):
            pos[t[0]] = (24 + c * 236, 20 + r * 70)
    width = 24 + (max(cols) + 1) * 236
    height = 20 + max(len(v) for v in cols.values()) * 70 + 10
    crit = critical_path()
    out = [f'<svg viewBox="0 0 {width} {height}" role="img" aria-label="작업 의존성 그래프"><defs>'
           '<marker id="a" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto"><path d="M0,0 L10,5 L0,10 z" fill="var(--edge)"/></marker>'
           '<marker id="ac" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto"><path d="M0,0 L10,5 L0,10 z" fill="var(--crit)"/></marker></defs>']
    for tid, _, _, deps, *_ in TASKS:
        for d in deps:
            (x1, y1), (x2, y2) = pos[d], pos[tid]
            x1 += 196; y1 += 23; y2 += 23; mx = (x1 + x2) / 2
            c = d in crit and tid in crit and crit.index(tid) == crit.index(d) + 1
            out.append(f'<path d="M{x1},{y1} C{mx},{y1} {mx},{y2} {x2},{y2}" class="edge{" crit" if c else ""}" marker-end="url(#{"ac" if c else "a"})"/>')
    for tid, title, lane, *_ in TASKS:
        x, y = pos[tid]
        st = STATUS[tid][0]
        mark = " ✓" if st == "done" else ""
        out.append(f'<g class="node{" crit" if tid in crit else ""}"><rect x="{x}" y="{y}" width="196" height="46" rx="8" style="--lane:{LANES[lane][1]}"/>'
                   f'<text x="{x+10}" y="{y+19}" class="tid">{tid} · {LANES[lane][0]}{mark}</text><text x="{x+10}" y="{y+36}" class="ttl">{esc(title)}</text></g>')
    out.append("</svg>")
    return "".join(out)


def critical_path():
    memo = {}
    by = {t[0]: t for t in TASKS}

    def longest(tid):
        if tid not in memo:
            deps = by[tid][3]
            memo[tid] = [tid] if not deps else max((longest(d) for d in deps), key=len) + [tid]
        return memo[tid]
    return max((longest(t[0]) for t in TASKS), key=len)


def main():
    w = waves()
    succ = {t[0]: [s[0] for s in TASKS if t[0] in s[3]] for t in TASKS}
    done = sum(1 for v in STATUS.values() if v[0] == "done")
    chip = lambda tid: f'<span class=chip style=--lane:{LANES[next(t for t in TASKS if t[0]==tid)[2]][1]}>{tid} {esc(next(t for t in TASKS if t[0]==tid)[1])}</span>'
    label = {"todo": "대기", "doing": "진행 중", "done": "완료"}
    rows = []
    for tid, title, lane, deps, desc, crit_done in TASKS:
        st, note = STATUS[tid]
        rows.append(f'<tr><td><b>{tid}</b></td><td><span class=chip style=--lane:{LANES[lane][1]}>{LANES[lane][0]}</span></td>'
                    f'<td><b>{esc(title)}</b><div class=sub>{esc(desc)}</div></td><td>{", ".join(deps) or "—"}</td><td>{", ".join(succ[tid]) or "—"}</td>'
                    f'<td>W{w[tid]}</td><td>{esc(crit_done)}</td><td><span class="st {"done" if st=="done" else "todo"}">{label[st]}</span>'
                    f'{f"<div class=sub>{note}</div>" if note else ""}</td></tr>')
    wave_rows = "".join(
        f'<tr><td>W{n}</td><td>{" ".join(chip(t[0]) for t in TASKS if w[t[0]]==n)}</td><td>병렬 {sum(1 for t in TASKS if w[t[0]]==n)}개</td></tr>'
        for n in sorted(set(w.values())))
    page = f'''<!doctype html>
<html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Anahtar · CLI 설치·에이전트 접근·완전 삭제 · Plan Ledger</title>
<style>
{CSS}</style></head><body><main>
<h1>CLI 설치·에이전트 접근·완전 삭제·CLI 세션 — Plan Ledger</h1>
<div class="meta">Anahtar · 작성 2026-12-15 · 브랜치 <code>improve/native-perf-safety</code> · 설계 원문 <code>plans/cli-install-and-agent-access.md</code> · 생성기 <code>plans/tools/gen_cli_agent_ledger.py</code> · 진행: <b>{done}/{len(TASKS)} 완료</b></div>

<h2>1. 결정 (D1–D15)</h2>
<table><tr><th>#</th><th>주제</th><th>결정</th></tr>{"".join(f"<tr><td><b>{a}</b></td><td>{esc(b)}</td><td>{esc(c)}</td></tr>" for a,b,c in DECISIONS)}</table>

<h2>2. 작업 의존성 그래프 (DAG)</h2>
<p>{" ".join(f'<span class=chip style=--lane:{c}>{n}</span>' for n,c in LANES.values())} <span class="chip" style="--lane:var(--crit)">빨간 선 = 임계 경로</span></p>
<div class="card">{svg()}</div>
<div class="note">임계 경로: <b>{" → ".join(f"{t} " + esc(next(x for x in TASKS if x[0]==t)[1]) for t in critical_path())}</b></div>

<h2>3. 병렬 실행 웨이브</h2>
<p class="sub">같은 웨이브의 작업은 서로 의존하지 않습니다. 실행은 레인별 서브에이전트(A 휴지통 · B CLI 배포 · C 에이전트 접근)가 각자 worktree에서 진행하고 메인이 병합합니다.</p>
<table><tr><th>웨이브</th><th>작업</th><th>병렬성</th></tr>{wave_rows}</table>

<h2>4. 작업 원장</h2>
<table><tr><th>ID</th><th>레인</th><th>작업</th><th>선행</th><th>후행</th><th>웨이브</th><th>완료 기준</th><th>상태</th></tr>{"".join(rows)}</table>

<h2>5. 실행 기록</h2>
<table><tr><th>구분</th><th>내용</th></tr>{"".join(f"<tr><td>{esc(a)}</td><td>{b}</td></tr>" for a,b in LOG)}</table>
</main></body></html>'''
    OUT.write_text(page)
    print("wrote", OUT.relative_to(ROOT), f"{done}/{len(TASKS)} done")


if __name__ == "__main__":
    main()

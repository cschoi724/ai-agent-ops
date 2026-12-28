---
name: aiops-owner
description: Owner(사용자) 전용 aiops 명령을 실행한다(approve, guard allow-structure-edit, seed, migrate, feedback config, agent rename/migrate-identities). 사용자가 /aiops-owner <명령> 으로 직접 입력할 때만 실행된다. 원격(Claude 앱)처럼 ! 셸 명령을 쓸 수 없을 때 쓴다.
disable-model-invocation: true
argument-hint: "<aiops 명령> 예: migrate --apply --target ."
allowed-tools: Bash("${CLAUDE_PROJECT_DIR}/.ai/bin/aiops" owner-run *)
---

# Owner 명령 결과

!`"${CLAUDE_PROJECT_DIR}/.ai/bin/aiops" owner-run --project "${CLAUDE_PROJECT_DIR}" '$ARGUMENTS'`

위 결과는 Owner(사용자)가 슬래시 명령으로 직접 실행한 것이다. 같은 명령을 다시 실행하지 않는다(Agent는 실행할 수 없다). 결과를 사용자에게 짧게 알리고, 성공했으면 이 명령을 기다리던 작업을 이어간다. 실패했으면 출력의 오류와 다음에 할 일을 알려 준다.

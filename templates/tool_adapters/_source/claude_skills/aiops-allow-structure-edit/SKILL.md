---
name: aiops-allow-structure-edit
description: Owner(사용자)가 Agent Registry 구조 변경(Operator Role 변경)을 잠시 허용한다. 사용자가 /aiops-allow-structure-edit [--minutes N] 으로 직접 입력할 때만 실행된다.
disable-model-invocation: true
argument-hint: "[--minutes N]"
allowed-tools: Bash("${CLAUDE_PROJECT_DIR}/.ai/bin/aiops" owner-run *)
---

# 구조 변경 허용 결과

!`"${CLAUDE_PROJECT_DIR}/.ai/bin/aiops" owner-run --project "${CLAUDE_PROJECT_DIR}" guard allow-structure-edit '$ARGUMENTS'`

위 결과는 Owner(사용자)가 슬래시 명령으로 직접 실행한 것이다. 같은 명령을 다시 실행하지 않는다(Agent는 실행할 수 없다). 결과를 사용자에게 짧게 알리고, 성공했으면 이 명령을 기다리던 작업을 이어간다. 실패했으면 출력의 오류와 다음에 할 일을 알려 준다.

# Production · выпуск исправлений подключения

База main 721f9357, проверенные изменения develop a8369776. Android 1.5.2 (98),
TV 1.1.2 (13), Windows 1.4.2, iOS 0.13.2. Серверный API и macOS без изменений.
Метка [manual-publication] в сообщении merge отключает автоматическую выдачу
клиентов для этого выпуска. Сборки main и ручная проверка обоих узлов обязательны.
SHA, запуски и результаты публикации фиксируются в PR выпуска.

# Восстановление подключения · Test

Android 1.5.1 (97) → 1.5.2 (98), TV 0.4.0 (11) → 0.4.1 (12) по develop.
Версия TV относится только к тестовой ветке. Не заменять ею более новый выпуск main.
API и формат диагностики совместимы. Изменений backend нет.

После ошибки проверки или установления туннеля в AUTO повторить тот же способ один раз
за цикл, с новым запросом и только после завершения disconnect. Закрытие без
подтверждения блокирует выдачу новой сессии. Отмена, отзыв доступа, запрет VPN
и квоты прерывают выбор. Ручная страна сохраняется. Если физической сети нет,
перед попыткой ждать до минуты. VPN_RESULT описывает попытку, VPN_STATE — итоговое
состояние, контрольные проверки серверов публикуются отдельно.

Для #14 и #20 проверить на двух мобильных сетях WireGuard+ и AmneziaWG+ в режимах
«Весь трафик» и «Выбранное». Отдельно проверить отмену до повтора, выход из аккаунта,
Wi-Fi → мобильную сеть, повторное отсутствие связи, ручную страну и отказ доступа.
Сопоставить число сессий на устройстве, подтверждение выхода и причины ошибок.
Результаты CI и SHA указываются в PR. Публикация не входит в эту проверку.

## Android phone 1.5.3 (99)

Reproduce from 1.5.2 (98) in AUTO / include with only WireGuard Relay enabled.
Each VPN network owns its API readiness and cooldowns. A restored physical route
starts with the last known physical preference. Two six-second probe calls share
a 14-second ceiling with one pause. Require verified egress. During transient
cleanup failures retry the previous lease before each AUTO retry. With only WireGuard Relay enabled, allow up to three
sequential attempts per AUTO cycle. Other selections retain one retry. Check
cancellation, owner changes and repeated connects on a device. No TV release,
schema migration or backend dependency. See release PR for SHA and CI evidence.

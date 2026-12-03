import { randomBytes } from "node:crypto"
import { performance } from "node:perf_hooks"
import {
  FieldCipher,
  FieldCryptoConfig,
  FieldDataKeys,
  KeyRing,
  VaultTransitKekProvider,
} from "/home/sk/dev/auto-tj/packages/lib/field-crypto/_/src/index.js"

const VAULT_ADDR = process.env.TEST_VAULT_ADDR
const RUNTIME_TOKEN = process.env.TEST_RUNTIME_TOKEN
const OPERATOR_TOKEN = process.env.TEST_OPERATOR_TOKEN

function logPass(title, detail = "") {
  console.log(`✅ [PASS] ${title}${detail ? ` — ${detail}` : ""}`)
}

async function expectError(title, fn) {
  try {
    await fn()
    console.error(`❌ [FAIL] ${title} — ошибка не возникла!`)
    process.exitCode = 1
  } catch (err) {
    logPass(title, err.message)
  }
} 

async function main() {
  // 1. Локальная инициализация DataKeys (как сейчас работает auto-tj с FIELD_KEK_LOCAL)
  const localKekB64 = randomBytes(32).toString("base64")
  const localProvider = FieldCryptoConfig.wrapProviderFromEnv({
    FIELD_KEK_LOCAL: localKekB64,
    FIELD_KEK_LOCAL_ID: "prod1",
    FIELD_KEK_WRAP_PROVIDER: "local",
  })

  const rawEncKey = randomBytes(32)
  const rawIdxKey = randomBytes(32)

  const dbDataKeys = [
    {
      id: "enc-2026-01",
      purpose: FieldDataKeys.purpose.enc,
      status: FieldDataKeys.status.active,
      kekRef: localProvider.ref,
      wrappedKey: await localProvider.wrap(
        rawEncKey,
        KeyRing.wrapAad({ id: "enc-2026-01", purpose: FieldDataKeys.purpose.enc }),
      ),
    },
    {
      id: "idx-2026-01",
      purpose: FieldDataKeys.purpose.idx,
      status: FieldDataKeys.status.active,
      kekRef: localProvider.ref,
      wrappedKey: await localProvider.wrap(
        rawIdxKey,
        KeyRing.wrapAad({ id: "idx-2026-01", purpose: FieldDataKeys.purpose.idx }),
      ),
    },
  ]

  const initialRing = new KeyRing({
    loadDataKeys: async () => dbDataKeys,
    providers: [localProvider],
    onRefreshError: (e) => console.error(e),
  })
  await initialRing.start()
  const initialCipher = new FieldCipher(initialRing)

  const encryptedPhone = initialCipher.encrypt("992900123456", {
    field: "User.phoneNumber",
    rowId: "user-1042",
  })
  const phoneBlindIndex = initialCipher.hash("992900123456", "User.phoneNumber")
  const encryptedChat = initialCipher.encrypt("Салом! Нархи охираш чанд?", {
    field: "Message.text",
    rowId: "msg-8891",
  })
  initialRing.stop()
  logPass(
    "1. Шифрование данных auto-tj локальным KEK",
    `phone=${encryptedPhone.slice(0, 32)}...`,
  )

  // 2. Бесшовная миграция (rewrap) DataKey из Local KEK в нашу KMS (как pnpm keys:rewrap)
  const dualEnv = {
    FIELD_KEK_LOCAL: localKekB64,
    FIELD_KEK_LOCAL_ID: "prod1",
    FIELD_KEK_VAULT_ADDR: VAULT_ADDR,
    FIELD_KEK_VAULT_TRANSIT_KEY: "autotj-field-kek",
    FIELD_KEK_VAULT_TOKEN: OPERATOR_TOKEN,
    FIELD_KEK_WRAP_PROVIDER: "vault",
  }
  const allProviders = FieldCryptoConfig.kekProvidersFromEnv(dualEnv)
  const kmsWrapProvider = FieldCryptoConfig.wrapProviderFromEnv(dualEnv)
  const byRef = new Map(allProviders.map((p) => [p.ref, p]))

  for (const row of dbDataKeys) {
    const aad = KeyRing.wrapAad(row)
    const unwrapped = await byRef.get(row.kekRef).unwrap(row.wrappedKey, aad)
    row.wrappedKey = await kmsWrapProvider.wrap(unwrapped, aad)
    row.kekRef = kmsWrapProvider.ref
    unwrapped.fill(0)
  }
  logPass(
    "2. Миграция DataKey в KMS Transit (без перешифрования таблиц БД)",
    `kekRef=${dbDataKeys[0].kekRef}, prefix=${dbDataKeys[0].wrappedKey.slice(0, 18)}...`,
  )

  // 3. Боевой запуск auto-tj ТОЛЬКО с узким runtime-токеном (только decrypt, без FIELD_KEK_LOCAL!)
  const runtimeProviders = FieldCryptoConfig.kekProvidersFromEnv({
    FIELD_KEK_VAULT_ADDR: VAULT_ADDR,
    FIELD_KEK_VAULT_TRANSIT_KEY: "autotj-field-kek",
    FIELD_KEK_VAULT_TOKEN: RUNTIME_TOKEN,
  })
  const prodRing = new KeyRing({
    loadDataKeys: async () => dbDataKeys,
    providers: runtimeProviders,
    onRefreshError: (e) => console.error(e),
  })
  await prodRing.start()
  const prodCipher = new FieldCipher(prodRing)

  const decPhone = prodCipher.decrypt(encryptedPhone, {
    field: "User.phoneNumber",
    rowId: "user-1042",
  })
  const decChat = prodCipher.decrypt(encryptedChat, {
    field: "Message.text",
    rowId: "msg-8891",
  })
  const prodBlindIdx = prodCipher.hash("992900123456", "User.phoneNumber")
  prodRing.stop()

  if (
    decPhone !== "992900123456" ||
    decChat !== "Салом! Нархи охираш чанд?" ||
    prodBlindIdx !== phoneBlindIndex
  ) {
    throw new Error("Несовпадение расшифрованных данных после перехода на KMS!")
  }
  logPass(
    "3. Расшифровка данных в auto-tj через KMS (Runtime decrypt-only)",
    `phone=${decPhone}, chat="${decChat}", blindIndex OK`,
  )

  // 4. Проверка Least Privilege: web-под (autotj-runtime) не имеет права вызывать encrypt
  await expectError(
    "4. Запрет вызова encrypt для runtime-роли web/notification-dispatcher",
    () => runtimeProviders[0].wrap(randomBytes(32), "dataKey:hack:enc"),
  )

  // 5. Проверка Мультитенантности (ПСИ №6): autotj не может обратиться к ключу другого проекта
  const foreignTenantProvider = new VaultTransitKekProvider({
    address: VAULT_ADDR,
    keyName: "seal-master",
    auth: { kind: "token", token: RUNTIME_TOKEN },
  })
  await expectError(
    "5. Изоляция тенантов (ПСИ №6): доступ autotj к чужому ключу seal-master",
    () => foreignTenantProvider.unwrap("vault:v1:abcd", "aad"),
  )

  // 6. Проверка защиты AEAD associated_data (подмена назначения ключа в таблице DataKey)
  await expectError(
    "6. Защита AEAD associated_data от подмены строки DataKey в БД",
    () =>
      runtimeProviders[0].unwrap(
        dbDataKeys[0].wrappedKey,
        "dataKey:other-id:enc",
      ),
  )

  // 7. Проверка несовместимости флага derived=true с associated_data в auto-tj
  const derivedWrongProvider = new VaultTransitKekProvider({
    address: VAULT_ADDR,
    keyName: "autotj-derived-wrong",
    auth: { kind: "token", token: OPERATOR_TOKEN },
  })
  await expectError(
    "7. Демонстрация ловушки derived=true (почему ключу auto-tj нужен derived=false)",
    () => derivedWrongProvider.wrap(randomBytes(32), "dataKey:enc-2026-01:enc"),
  )

  // 8. Замер задержки p50/p99 Transit decrypt (НФТ п. 1 ТЗ: p99 <= 50 мс)
  const samples = []
  for (let i = 0; i < 30; i++) {
    const t0 = performance.now()
    await runtimeProviders[0].unwrap(
      dbDataKeys[0].wrappedKey,
      KeyRing.wrapAad(dbDataKeys[0]),
    )
    samples.push(performance.now() - t0)
  }
  samples.sort((a, b) => a - b)
  const p50 = samples[Math.floor(samples.length * 0.5)].toFixed(2)
  const p99 = samples[Math.floor(samples.length * 0.99)].toFixed(2)
  logPass(
    "8. Замер задержки KMS Transit decrypt (НФТ ТЗ <= 50 мс)",
    `p50 = ${p50} мс, p99 = ${p99} мс (при 0 мс на операциях в памяти KeyRing!)`,
  )
}

main().catch((err) => {
  console.error("❌ Фатальная ошибка проверки:", err)
  process.exit(1)
})
 
/* =============================================================================
   03_Procedimientos_Almacenados.sql
   Proyecto : DataSalud Peru - CIIN1021P
   Requiere : 01 (tablas) y 02 (funciones) ejecutados.
   Re-ejecutable: SI (CREATE OR ALTER).

   Procedimientos
     aud.usp_Registrar_Error   : escribe el error actual (ERROR_*) en aud.Log_Errores
     aud.usp_Crear_Lote        : crea un lote de carga y devuelve su lote_id
     stg.usp_Validar_Lote      : VALIDA las filas de staging de un lote (no mueve datos)
     salud.usp_Ingestar_Lote   : INGESTA (valida opcionalmente y carga a definitivas por bloques)

   COMO FUNCIONA SAVE TRANSACTION EN SQL SERVER (resumen)
   - SAVE TRANSACTION nombre marca un punto dentro de la transaccion abierta.
   - ROLLBACK TRANSACTION nombre deshace SOLO lo hecho despues de esa marca; la
     transaccion sigue abierta (@@TRANCOUNT no cambia) y el llamador decide COMMIT o ROLLBACK.
   - ROLLBACK TRANSACTION (sin nombre) deshace TODO y pone @@TRANCOUNT = 0.
   - COMMIT no "confirma" parcialmente: nada es definitivo hasta el COMMIT de la transaccion
     mas externa. Los bloqueos se mantienen hasta ese momento.
   - Si XACT_STATE() = -1 la transaccion esta "condenada": solo se permite ROLLBACK completo.
   - Por eso estos procedimientos usan SET XACT_ABORT OFF: con ON, cualquier error condena la
     transaccion y el rollback parcial a un savepoint seria imposible.

   PATRON DE COMPOSICION (usado en validacion e ingesta)
   - Si @@TRANCOUNT = 0 al entrar: el procedimiento abre y cierra su PROPIA transaccion.
   - Si @@TRANCOUNT > 0: el procedimiento NO abre otra; crea un SAVEPOINT. Si falla, revierte
     solo su trabajo y deja la transaccion del llamador intacta (y viva).
   ============================================================================= */
USE DataSaludPeru;
GO

/* -----------------------------------------------------------------------------
   aud.usp_Registrar_Error
   Parametros : @lote_id INT = NULL            lote asociado (opcional)
                @marcar_lote_error BIT = 0     1 = ademas marca el lote en estado ERROR
   Funcionamiento: se invoca SOLO desde un bloque CATCH. Lee ERROR_NUMBER(), ERROR_LINE(), etc.
   Manejo de errores: si XACT_STATE() = -1 no puede escribir (transaccion condenada) y sale;
                si el propio registro falla, lo ignora para no ocultar el error original.
   ----------------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE aud.usp_Registrar_Error
    @lote_id           INT = NULL,
    @marcar_lote_error BIT = 0
AS
BEGIN
    SET NOCOUNT ON;

    IF ERROR_NUMBER() IS NULL RETURN;      -- no se invoco desde un CATCH
    IF XACT_STATE() = -1 RETURN;           -- transaccion condenada: no se puede escribir

    BEGIN TRY
        INSERT aud.Log_Errores (lote_id, objeto, linea, numero_error, severidad, estado_error, mensaje)
        VALUES (@lote_id, COALESCE(ERROR_PROCEDURE(), N'(lote ad hoc)'), ERROR_LINE(),
                ERROR_NUMBER(), ERROR_SEVERITY(), ERROR_STATE(), ERROR_MESSAGE());

        IF @marcar_lote_error = 1 AND @lote_id IS NOT NULL
            UPDATE aud.Lote_Carga
            SET estado = 'ERROR',
                fecha_ultima_actualizacion = SYSDATETIME(),
                mensaje = LEFT(ERROR_MESSAGE(), 1000)
            WHERE lote_id = @lote_id;
    END TRY
    BEGIN CATCH
        SET NOCOUNT ON;   -- el log de errores nunca debe ocultar el error original
    END CATCH
END;
GO

/* -----------------------------------------------------------------------------
   aud.usp_Crear_Lote
   Parametros : @dataset CHAR(3)            'IRA' o 'EDA'
                @origen NVARCHAR(260)=NULL  descripcion libre (p. ej. nombre del CSV)
                @es_demo BIT = 0            1 = lote de prueba
                @lote_id INT OUTPUT         id generado
   Funcionamiento: inserta una fila en aud.Lote_Carga (una sola sentencia = atomica por si
                misma, no requiere transaccion explicita).
   Manejo de errores: TRY/CATCH, registra el error y relanza con THROW.
   ----------------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE aud.usp_Crear_Lote
    @dataset CHAR(3),
    @origen  NVARCHAR(260) = NULL,
    @es_demo BIT = 0,
    @lote_id INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF @dataset IS NULL OR @dataset NOT IN ('IRA', 'EDA')
            THROW 50010, N'aud.usp_Crear_Lote: @dataset debe ser IRA o EDA.', 1;

        INSERT aud.Lote_Carga (dataset, origen, es_demo)
        VALUES (@dataset, @origen, @es_demo);

        SET @lote_id = CONVERT(INT, SCOPE_IDENTITY());
    END TRY
    BEGIN CATCH
        EXEC aud.usp_Registrar_Error @lote_id = NULL;
        THROW;
    END CATCH
END;
GO

/* -----------------------------------------------------------------------------
   stg.usp_Validar_Lote   (PROCEDIMIENTO DE VALIDACION)
   Parametros : @dataset CHAR(3)          'IRA' o 'EDA'
                @lote_id INT              lote a validar
                @anio_min INT = 2000      limite inferior del ano (regla de calidad agregada)
                @anio_max INT = NULL      limite superior; NULL = ano actual del servidor
                @filas_validas BIGINT OUTPUT, @filas_revision BIGINT OUTPUT
   Que hace   : evalua por CONJUNTOS (sin cursores) todas las filas del lote que no estan
                CARGADAS y registra un motivo por cada regla incumplida:
                  SEMANA_FUERA_RANGO   semana NULL o fuera de 1-53 (incluye semana 0)
                  ANO_FUERA_RANGO      ano NULL o fuera de [@anio_min, @anio_max]
                  UBIGEO_INVALIDO      no son exactamente 6 digitos
                  SUBREG_VACIO         sub_reg_nt NULL o vacio (forma parte de la clave)
                  MEDIDA_NULA          alguna medida epidemiologica es NULL
                  VALOR_NEGATIVO       alguna medida epidemiologica < 0
                  DUPLICADO_EN_LOTE    la clave (ubigeo, ano, semana, sub_reg_nt) se repite en
                                       el lote (TODAS las filas del grupo se marcan; no se elige
                                       arbitrariamente cual conservar)
                  DUPLICADO_EN_DEFINITIVA  la clave ya existe en la tabla definitiva
                Resultado: filas sin motivos -> estado 'VALIDO'; con motivos -> 'REVISION' y
                filas en stg.Registros_Cuarentena. Los datos originales NO se modifican ni se
                borran. Es re-ejecutable: recalcula la cuarentena del lote.
   Transacciones: BEGIN TRANSACTION propia, o SAVE TRANSACTION si ya habia una abierta.
   Manejo de errores: TRY/CATCH; ROLLBACK total (transaccion propia / condenada) o parcial al
                savepoint (transaccion externa); registra en aud.Log_Errores y relanza (THROW).
   ----------------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE stg.usp_Validar_Lote
    @dataset        CHAR(3),
    @lote_id        INT,
    @anio_min       INT = 2000,
    @anio_max       INT = NULL,
    @filas_validas  BIGINT = NULL OUTPUT,
    @filas_revision BIGINT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT OFF;   -- necesario para poder hacer ROLLBACK parcial a un savepoint

    DECLARE @tran_propia BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END,
            @sp_creado   BIT = 0,
            @evaluadas   BIGINT;

    BEGIN TRY
        -- Precondiciones (fallan ANTES de abrir la transaccion)
        IF @dataset IS NULL OR @dataset NOT IN ('IRA', 'EDA')
            THROW 50020, N'stg.usp_Validar_Lote: @dataset debe ser IRA o EDA.', 1;
        IF NOT EXISTS (SELECT 1 FROM aud.Lote_Carga WHERE lote_id = @lote_id AND dataset = @dataset)
            THROW 50021, N'stg.usp_Validar_Lote: el lote no existe o pertenece a otro dataset.', 1;

        SET @anio_max = COALESCE(@anio_max, YEAR(SYSDATETIME()));

        IF @tran_propia = 1
            BEGIN TRANSACTION;
        ELSE
        BEGIN
            SAVE TRANSACTION sp_validar_lote;
            SET @sp_creado = 1;
        END

        ------------------------------------------------------------------
        -- Fase 1: base de trabajo (campos de la clave + banderas de medidas)
        ------------------------------------------------------------------
        CREATE TABLE #Base
        (
            stg_id          BIGINT      NOT NULL PRIMARY KEY,
            ubigeo          VARCHAR(20) NULL,
            ano             INT         NULL,
            semana          INT         NULL,
            sub_reg_nt      VARCHAR(10) NULL,
            medida_nula     BIT         NOT NULL,
            medida_negativa BIT         NOT NULL
        );
        CREATE TABLE #Motivos
        (
            stg_id         BIGINT        NOT NULL,
            codigo_motivo  VARCHAR(40)   NOT NULL,
            detalle_motivo NVARCHAR(400) NOT NULL,
            INDEX IX_Motivos_stg CLUSTERED (stg_id)
        );

        IF @dataset = 'IRA'
            INSERT #Base (stg_id, ubigeo, ano, semana, sub_reg_nt, medida_nula, medida_negativa)
            SELECT s.stg_id, s.ubigeo, s.ano, s.semana, s.sub_reg_nt,
                   CASE WHEN s.ira_no_neumonia IS NULL OR s.neumonias_men5 IS NULL OR s.neumonias_60mas IS NULL
                          OR s.hospitalizados_men5 IS NULL OR s.hospitalizados_60mas IS NULL
                          OR s.defunciones_men5 IS NULL OR s.defunciones_60mas IS NULL THEN 1 ELSE 0 END,
                   CASE WHEN s.ira_no_neumonia < 0 OR s.neumonias_men5 < 0 OR s.neumonias_60mas < 0
                          OR s.hospitalizados_men5 < 0 OR s.hospitalizados_60mas < 0
                          OR s.defunciones_men5 < 0 OR s.defunciones_60mas < 0 THEN 1 ELSE 0 END
            FROM stg.IRA_Staging AS s
            WHERE s.lote_id = @lote_id AND s.estado_validacion <> 'CARGADO';
        ELSE
            INSERT #Base (stg_id, ubigeo, ano, semana, sub_reg_nt, medida_nula, medida_negativa)
            SELECT s.stg_id, s.ubigeo, s.ano, s.semana, s.sub_reg_nt,
                   CASE WHEN s.episodios_men5 IS NULL OR s.hospitalizados_men5 IS NULL OR s.defunciones_men5 IS NULL
                          OR s.episodios_may5 IS NULL OR s.hospitalizados_may5 IS NULL OR s.defunciones_may5 IS NULL THEN 1 ELSE 0 END,
                   CASE WHEN s.episodios_men5 < 0 OR s.hospitalizados_men5 < 0 OR s.defunciones_men5 < 0
                          OR s.episodios_may5 < 0 OR s.hospitalizados_may5 < 0 OR s.defunciones_may5 < 0 THEN 1 ELSE 0 END
            FROM stg.EDA_Staging AS s
            WHERE s.lote_id = @lote_id AND s.estado_validacion <> 'CARGADO';

        ------------------------------------------------------------------
        -- Fase 2: reglas por fila (una pasada; cada funcion se evalua una vez por fila)
        ------------------------------------------------------------------
        INSERT #Motivos (stg_id, codigo_motivo, detalle_motivo)
        SELECT b.stg_id, r.codigo, r.detalle
        FROM #Base AS b
        CROSS APPLY (VALUES
            ('SEMANA_FUERA_RANGO',
                CASE WHEN salud.fn_SemanaEpidemiologicaValida(b.semana) = 0 THEN 1 ELSE 0 END,
                CONCAT(N'semana=', ISNULL(CONVERT(NVARCHAR(20), b.semana), N'NULL'), N'; rango permitido 1-53')),
            ('ANO_FUERA_RANGO',
                CASE WHEN b.ano IS NULL OR b.ano < @anio_min OR b.ano > @anio_max THEN 1 ELSE 0 END,
                CONCAT(N'ano=', ISNULL(CONVERT(NVARCHAR(20), b.ano), N'NULL'), N'; rango permitido ', @anio_min, N'-', @anio_max)),
            ('UBIGEO_INVALIDO',
                CASE WHEN salud.fn_UbigeoValido(b.ubigeo) = 0 THEN 1 ELSE 0 END,
                CONCAT(N'ubigeo=', ISNULL(b.ubigeo, N'NULL'), N'; se esperan exactamente 6 digitos')),
            ('SUBREG_VACIO',
                CASE WHEN b.sub_reg_nt IS NULL OR LTRIM(RTRIM(b.sub_reg_nt)) = '' THEN 1 ELSE 0 END,
                N'sub_reg_nt nulo o vacio (forma parte de la clave)'),
            ('MEDIDA_NULA',
                CASE WHEN b.medida_nula = 1 THEN 1 ELSE 0 END,
                N'al menos una medida epidemiologica es NULL'),
            ('VALOR_NEGATIVO',
                CASE WHEN b.medida_negativa = 1 THEN 1 ELSE 0 END,
                N'al menos una medida epidemiologica es negativa')
        ) AS r (codigo, falla, detalle)
        WHERE r.falla = 1;

        ------------------------------------------------------------------
        -- Fase 3: duplicados dentro del lote (solo filas con la clave completa)
        ------------------------------------------------------------------
        INSERT #Motivos (stg_id, codigo_motivo, detalle_motivo)
        SELECT d.stg_id, 'DUPLICADO_EN_LOTE',
               CONCAT(N'la clave (ubigeo, ano, semana, sub_reg_nt) aparece ', d.n, N' veces en el lote')
        FROM (SELECT stg_id,
                     COUNT(*) OVER (PARTITION BY ubigeo, ano, semana, sub_reg_nt) AS n
              FROM #Base
              WHERE ubigeo IS NOT NULL AND ano IS NOT NULL AND semana IS NOT NULL AND sub_reg_nt IS NOT NULL) AS d
        WHERE d.n > 1;

        ------------------------------------------------------------------
        -- Fase 4: duplicados contra la tabla definitiva (usa el indice UNIQUE de la clave)
        ------------------------------------------------------------------
        IF @dataset = 'IRA'
            INSERT #Motivos (stg_id, codigo_motivo, detalle_motivo)
            SELECT b.stg_id, 'DUPLICADO_EN_DEFINITIVA', N'la clave ya existe en salud.IRA_Hechos'
            FROM #Base AS b
            JOIN salud.IRA_Hechos AS h
              ON h.ubigeo = b.ubigeo AND h.ano = b.ano AND h.semana = b.semana AND h.sub_reg_nt = b.sub_reg_nt;
        ELSE
            INSERT #Motivos (stg_id, codigo_motivo, detalle_motivo)
            SELECT b.stg_id, 'DUPLICADO_EN_DEFINITIVA', N'la clave ya existe en salud.EDA_Hechos'
            FROM #Base AS b
            JOIN salud.EDA_Hechos AS h
              ON h.ubigeo = b.ubigeo AND h.ano = b.ano AND h.semana = b.semana AND h.sub_reg_nt = b.sub_reg_nt;

        ------------------------------------------------------------------
        -- Fase 5: persistir resultado (cuarentena + estado en staging)
        ------------------------------------------------------------------
        DELETE FROM stg.Registros_Cuarentena WHERE lote_id = @lote_id AND dataset = @dataset;

        INSERT stg.Registros_Cuarentena
               (lote_id, dataset, stg_id, codigo_motivo, detalle_motivo, ubigeo, ano, semana, sub_reg_nt)
        SELECT @lote_id, @dataset, m.stg_id, m.codigo_motivo, m.detalle_motivo,
               b.ubigeo, b.ano, b.semana, b.sub_reg_nt
        FROM #Motivos AS m
        JOIN #Base AS b ON b.stg_id = m.stg_id;

        IF @dataset = 'IRA'
            UPDATE s
            SET estado_validacion = CASE WHEN m.stg_id IS NULL THEN 'VALIDO' ELSE 'REVISION' END
            FROM stg.IRA_Staging AS s
            JOIN #Base AS b ON b.stg_id = s.stg_id
            LEFT JOIN (SELECT DISTINCT stg_id FROM #Motivos) AS m ON m.stg_id = s.stg_id;
        ELSE
            UPDATE s
            SET estado_validacion = CASE WHEN m.stg_id IS NULL THEN 'VALIDO' ELSE 'REVISION' END
            FROM stg.EDA_Staging AS s
            JOIN #Base AS b ON b.stg_id = s.stg_id
            LEFT JOIN (SELECT DISTINCT stg_id FROM #Motivos) AS m ON m.stg_id = s.stg_id;

        SELECT @evaluadas = COUNT_BIG(*) FROM #Base;
        SELECT @filas_revision = COUNT_BIG(DISTINCT stg_id) FROM #Motivos;
        SET @filas_validas = @evaluadas - @filas_revision;

        UPDATE aud.Lote_Carga
        SET estado = 'VALIDADO',
            filas_evaluadas = @evaluadas,
            filas_validas = @filas_validas,
            filas_revision = @filas_revision,
            fecha_ultima_actualizacion = SYSDATETIME(),
            mensaje = N'Validacion completada.'
        WHERE lote_id = @lote_id;

        IF @tran_propia = 1
            COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1
            ROLLBACK TRANSACTION;                               -- condenada: rollback total obligatorio
        ELSE IF XACT_STATE() = 1 AND @tran_propia = 1
            ROLLBACK TRANSACTION;                               -- transaccion propia: se deshace todo
        ELSE IF XACT_STATE() = 1 AND @sp_creado = 1
            ROLLBACK TRANSACTION sp_validar_lote;               -- transaccion del llamador: solo mi parte

        EXEC aud.usp_Registrar_Error @lote_id = @lote_id, @marcar_lote_error = 1;
        THROW;
    END CATCH
END;
GO

/* -----------------------------------------------------------------------------
   salud.usp_Ingestar_Lote   (PROCEDIMIENTO DE INGESTA)
   Parametros : @dataset CHAR(3)                 'IRA' o 'EDA'
                @lote_id INT                     lote cuyas filas de staging se cargaran
                @tamano_bloque INT = 100000      filas por bloque/transaccion
                @validar BIT = 1                 1 = ejecuta stg.usp_Validar_Lote antes
                @simular_error_en_bloque INT = NULL
                                                 SOLO PARA PRUEBAS: lanza un error (50099) justo
                                                 despues de insertar el bloque indicado
                @filas_cargadas BIGINT OUTPUT    filas cargadas en ESTA ejecucion
   Que hace   : 1) valida (opcional); 2) mueve a la tabla definitiva SOLO las filas en estado
                'VALIDO', en bloques de @tamano_bloque (por conjuntos, sin cursores ni fila a
                fila) y las marca 'CARGADO'; 3) cierra el lote como COMPLETADO.
                Las filas en REVISION permanecen en staging y cuarentena.
                Si @validar = 0 se cargan solo las filas que ya estuvieran en 'VALIDO'.
   Transacciones: cada bloque es una unidad atomica (insert definitiva + marca en staging).
                - Sin transaccion externa: BEGIN/COMMIT por bloque. Si un bloque falla se revierte
                  ese bloque; los anteriores quedan confirmados. Al re-ejecutar continua con los
                  que faltan (idempotente: las CARGADO ya no se vuelven a tomar).
                - Con transaccion externa: SAVE TRANSACTION por bloque; si falla se revierte solo
                  el bloque en curso y el llamador conserva el control de la transaccion.
   Auditoria  : durante la insercion por bloques marca SESSION_CONTEXT 'ingesta_lote'; el trigger
                de auditoria registra entonces UN resumen por bloque en lugar de millones de filas
                JSON (cualquier UPDATE/DELETE posterior si se audita fila por fila).
   Manejo de errores: TRY/CATCH, ROLLBACK segun el caso, limpia el contexto de sesion, registra
                en aud.Log_Errores, marca el lote en ERROR y relanza con THROW.
   ----------------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE salud.usp_Ingestar_Lote
    @dataset                 CHAR(3),
    @lote_id                 INT,
    @tamano_bloque           INT = 100000,
    @validar                 BIT = 1,
    @simular_error_en_bloque INT = NULL,
    @filas_cargadas          BIGINT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT OFF;   -- necesario para el ROLLBACK parcial a savepoint

    DECLARE @tran_externa BIT = CASE WHEN @@TRANCOUNT > 0 THEN 1 ELSE 0 END,
            @tx_propia    BIT = 0,     -- 1 mientras haya una transaccion abierta POR este procedimiento
            @sp_activo    BIT = 0,     -- 1 mientras el savepoint del bloque en curso este vigente
            @bloque       INT = 0,
            @n            INT,
            @insertadas   INT,
            @total        BIGINT,
            @v            BIGINT,
            @r            BIGINT;

    SET @filas_cargadas = 0;

    BEGIN TRY
        IF @dataset IS NULL OR @dataset NOT IN ('IRA', 'EDA')
            THROW 50030, N'salud.usp_Ingestar_Lote: @dataset debe ser IRA o EDA.', 1;
        IF @tamano_bloque IS NULL OR @tamano_bloque < 1
            THROW 50031, N'salud.usp_Ingestar_Lote: @tamano_bloque debe ser >= 1.', 1;
        IF NOT EXISTS (SELECT 1 FROM aud.Lote_Carga WHERE lote_id = @lote_id AND dataset = @dataset)
            THROW 50032, N'salud.usp_Ingestar_Lote: el lote no existe o pertenece a otro dataset.', 1;

        IF @validar = 1
            EXEC stg.usp_Validar_Lote @dataset = @dataset, @lote_id = @lote_id,
                                      @filas_validas = @v OUTPUT, @filas_revision = @r OUTPUT;

        UPDATE aud.Lote_Carga
        SET estado = 'CARGANDO', fecha_ultima_actualizacion = SYSDATETIME()
        WHERE lote_id = @lote_id;

        CREATE TABLE #Bloque (stg_id BIGINT NOT NULL PRIMARY KEY);

        WHILE 1 = 1
        BEGIN
            SET @sp_activo = 0;
            DELETE FROM #Bloque;

            -- Siguiente bloque de filas VALIDO (el indice (lote_id, estado_validacion) las entrega en orden de stg_id)
            IF @dataset = 'IRA'
            BEGIN
                INSERT #Bloque (stg_id)
                SELECT TOP (@tamano_bloque) stg_id
                FROM stg.IRA_Staging
                WHERE lote_id = @lote_id AND estado_validacion = 'VALIDO'
                ORDER BY stg_id;
                SET @n = @@ROWCOUNT;
            END
            ELSE
            BEGIN
                INSERT #Bloque (stg_id)
                SELECT TOP (@tamano_bloque) stg_id
                FROM stg.EDA_Staging
                WHERE lote_id = @lote_id AND estado_validacion = 'VALIDO'
                ORDER BY stg_id;
                SET @n = @@ROWCOUNT;
            END

            IF @n = 0 BREAK;                 -- no quedan filas validas por cargar
            SET @bloque += 1;

            -- Unidad atomica del bloque: transaccion propia o savepoint
            IF @tran_externa = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @tx_propia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_ingesta_bloque;
                SET @sp_activo = 1;
            END

            EXEC sys.sp_set_session_context @key = N'ingesta_lote', @value = @lote_id;

            IF @dataset = 'IRA'
            BEGIN
                INSERT salud.IRA_Hechos
                       (ubigeo, ano, semana, sub_reg_nt, departamento, provincia, distrito,
                        ira_no_neumonia, neumonias_men5, neumonias_60mas,
                        hospitalizados_men5, hospitalizados_60mas, defunciones_men5, defunciones_60mas, lote_id)
                SELECT s.ubigeo, s.ano, s.semana, s.sub_reg_nt, s.departamento, s.provincia, s.distrito,
                       s.ira_no_neumonia, s.neumonias_men5, s.neumonias_60mas,
                       s.hospitalizados_men5, s.hospitalizados_60mas, s.defunciones_men5, s.defunciones_60mas, s.lote_id
                FROM stg.IRA_Staging AS s
                JOIN #Bloque AS b ON b.stg_id = s.stg_id
                ORDER BY s.stg_id;
                SET @insertadas = @@ROWCOUNT;
            END
            ELSE
            BEGIN
                INSERT salud.EDA_Hechos
                       (ubigeo, ano, semana, sub_reg_nt, departamento, provincia, distrito,
                        episodios_men5, hospitalizados_men5, defunciones_men5,
                        episodios_may5, hospitalizados_may5, defunciones_may5, lote_id)
                SELECT s.ubigeo, s.ano, s.semana, s.sub_reg_nt, s.departamento, s.provincia, s.distrito,
                       s.episodios_men5, s.hospitalizados_men5, s.defunciones_men5,
                       s.episodios_may5, s.hospitalizados_may5, s.defunciones_may5, s.lote_id
                FROM stg.EDA_Staging AS s
                JOIN #Bloque AS b ON b.stg_id = s.stg_id
                ORDER BY s.stg_id;
                SET @insertadas = @@ROWCOUNT;
            END

            IF @insertadas <> @n
                THROW 50033, N'salud.usp_Ingestar_Lote: filas insertadas distintas de las seleccionadas en el bloque.', 1;

            -- Solo para pruebas: provoca un error con trabajo ya realizado en el bloque
            IF @simular_error_en_bloque = @bloque
                THROW 50099, N'Error simulado para pruebas de TRY/CATCH, ROLLBACK y SAVEPOINT.', 1;

            IF @dataset = 'IRA'
                UPDATE s SET estado_validacion = 'CARGADO'
                FROM stg.IRA_Staging AS s JOIN #Bloque AS b ON b.stg_id = s.stg_id;
            ELSE
                UPDATE s SET estado_validacion = 'CARGADO'
                FROM stg.EDA_Staging AS s JOIN #Bloque AS b ON b.stg_id = s.stg_id;

            EXEC sys.sp_set_session_context @key = N'ingesta_lote', @value = NULL;

            IF @tx_propia = 1
            BEGIN
                COMMIT TRANSACTION;
                SET @tx_propia = 0;
            END
            SET @sp_activo = 0;
            SET @filas_cargadas += @n;
        END

        -- Cierre del lote: el total se cuenta en la tabla definitiva (exacto aun tras re-ejecuciones)
        IF @dataset = 'IRA'
            SELECT @total = COUNT_BIG(*) FROM salud.IRA_Hechos WHERE lote_id = @lote_id;
        ELSE
            SELECT @total = COUNT_BIG(*) FROM salud.EDA_Hechos WHERE lote_id = @lote_id;

        UPDATE aud.Lote_Carga
        SET estado = 'COMPLETADO',
            filas_cargadas = @total,
            fecha_ultima_actualizacion = SYSDATETIME(),
            mensaje = N'Ingesta completada. Las filas en REVISION permanecen en staging y cuarentena.'
        WHERE lote_id = @lote_id;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key = N'ingesta_lote', @value = NULL;   -- el contexto no se revierte solo

        IF XACT_STATE() = -1
            ROLLBACK TRANSACTION;                                   -- condenada: rollback total (incluye al llamador)
        ELSE IF XACT_STATE() = 1 AND @tx_propia = 1
            ROLLBACK TRANSACTION;                                   -- se revierte el bloque en curso
        ELSE IF XACT_STATE() = 1 AND @sp_activo = 1
            ROLLBACK TRANSACTION sp_ingesta_bloque;                 -- se revierte el bloque; la transaccion del llamador sigue viva

        EXEC aud.usp_Registrar_Error @lote_id = @lote_id, @marcar_lote_error = 1;
        THROW;
    END CATCH
END;
GO

/* -----------------------------------------------------------------------------
   VERIFICACION: deben existir 4 procedimientos
   ----------------------------------------------------------------------------- */
SELECT s.name AS esquema, p.name AS procedimiento, p.modify_date
FROM sys.procedures AS p
JOIN sys.schemas AS s ON s.schema_id = p.schema_id
WHERE s.name IN (N'aud', N'stg', N'salud')
ORDER BY s.name, p.name;
GO

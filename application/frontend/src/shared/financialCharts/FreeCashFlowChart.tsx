import React from 'react';
import { Box, Stack, Typography } from '@mui/material';
import {
  Bar,
  BarChart,
  Cell,
  LabelList,
  ReferenceDot,
  ReferenceLine,
  Tooltip,
  XAxis,
  YAxis,
} from 'recharts';
import { inDeclarationOrder } from './drawOrder';
import { colorByRole } from './colorRoles';
import type { FreeCashFlowTrend } from './types';
import { useChartSize } from './useChartSize';

type Point = FreeCashFlowTrend['points'][number];
type Row = Point & { amountMillions: number | null; periodLabel: string };

const MILLION = 1_000_000;
const CHART_HEIGHT = 305;
const COMPACT_TOP_MARGIN = 75;
const CHART_BOTTOM = 275;
const exactNumber = new Intl.NumberFormat('ja-JP', {
  maximumFractionDigits: 6,
});

export function periodTickFontSize(
  labels: string[],
  chartWidth: number,
): number {
  if (chartWidth <= 0 || labels.length === 0) {
    return 16;
  }
  // 数字とスラッシュの文字幅を見込み、5つの年/月を省かずに並べられる最大サイズ。
  const widestLabelEm = Math.max(
    ...labels.map((label) =>
      [...label].reduce(
        (width, char) => width + (char === '/' ? 0.34 : 0.56),
        0,
      ),
    ),
  );
  const slotWidth = (chartWidth - 8) / labels.length;
  return Math.max(
    10,
    Math.min(16, Math.floor((slotWidth - 0.5) / widestLabelEm)),
  );
}

export function amountLabel(yen: number): string {
  return exactNumber.format(yen / MILLION);
}

function exactAmount(yen: number): string {
  return `${amountLabel(yen)}百万円`;
}

function paddedBound(value: number): number {
  if (value === 0) {
    return 0;
  }
  const step = 10 ** Math.floor(Math.log10(value)) / 2;
  return Math.ceil((value * 1.15) / step) * step;
}

type ValueLabelProps = {
  x?: number;
  y?: number;
  width?: number;
  height?: number;
  // LabelListのdataKeyに指定した年
  value?: number | string | null;
  rows?: Row[];
  compact?: boolean;
  compactPositions?: { x: number; y: number }[];
};

function ValueLabel(props: ValueLabelProps) {
  const { x, y, width, height, value, rows, compact, compactPositions } = props;
  // rechartsは金額のない年の棒を描かず、LabelListのindexは描いた棒の番号になる。
  // 金額と狭いカードでの位置は、年で元の行から引く
  const rowIndex = rows?.findIndex((row) => row.year === value) ?? -1;
  const amount = rowIndex >= 0 ? rows?.[rowIndex]?.amount : null;
  if (x == null || y == null || width == null || amount == null) {
    return null;
  }
  const labelY = amount < 0 && height != null ? y + height - 7 : y - 7;
  const label = amountLabel(amount);
  const compactPosition = compact ? compactPositions?.[rowIndex] : null;
  return (
    <text
      x={compactPosition?.x ?? x + width / 2}
      y={compactPosition?.y ?? labelY}
      textAnchor="middle"
      fontSize={16}
      fill={amount < 0 ? colorByRole.cashDecrease : colorByRole.cashIncrease}
    >
      {label}
    </text>
  );
}

function estimateAmountWidth(label: string): number {
  return [...label].reduce(
    (width, char) => width + (char === ',' || char === '.' ? 5 : 9),
    0,
  );
}

export function compactAmountPositions(
  amounts: (number | null)[],
  domain: [number, number],
  chartWidth: number,
): { x: number; y: number }[] {
  if (chartWidth <= 0 || amounts.length === 0) {
    return [];
  }
  const slotWidth = (chartWidth - 8) / amounts.length;
  const plotHeight = CHART_BOTTOM - COMPACT_TOP_MARGIN;
  const span = domain[1] - domain[0];
  const zeroY = COMPACT_TOP_MARGIN + (domain[1] / span) * plotHeight;
  const placed: { x: number; y: number; width: number; height: number }[] = [];

  // 欠損年の「データなし」は基準線の上に固定されるため、その場所も空ける。
  amounts.forEach((amount, index) => {
    if (amount == null) {
      placed.push({
        x: 4 + (index + 0.5) * slotWidth,
        y: zeroY - 7,
        width: 51,
        height: 12,
      });
    }
  });

  return amounts.map((amount, index) => {
    if (amount == null) {
      return { x: 0, y: 0 };
    }
    const width = estimateAmountWidth(amountLabel(amount));
    const center = 4 + (index + 0.5) * slotWidth;
    const x = Math.min(
      chartWidth - width / 2 - 2,
      Math.max(width / 2 + 2, center),
    );
    const desiredY =
      zeroY - (amount > 0 ? (amount / MILLION / span) * plotHeight : 0) - 7;
    let y = Math.max(19, desiredY);
    while (
      y >= 19 &&
      placed.some(
        (other) =>
          Math.abs(x - other.x) < (width + other.width) / 2 + 2 &&
          Math.abs(y - other.y) < (19 + other.height) / 2 + 0.5,
      )
    ) {
      y -= 20;
    }
    y = Math.max(19, y);
    placed.push({ x, y, width, height: 19 });
    return { x, y };
  });
}

function PointTooltip({
  active,
  payload,
}: {
  active?: boolean;
  payload?: { payload: Row }[];
}) {
  const point = payload?.[0]?.payload;
  if (
    !active ||
    !point ||
    point.amount == null ||
    point.operatingCf == null ||
    point.investingCf == null
  ) {
    return null;
  }
  return (
    <Box
      sx={{
        bgcolor: '#fff',
        border: '1px solid #ccc',
        p: '10px',
        fontSize: 14,
        textAlign: 'left',
      }}
    >
      <div>
        {point.fiscalYearStartDate} ～ {point.fiscalYearEndDate}
      </div>
      <div>営業CF：{exactAmount(point.operatingCf)}</div>
      <div>投資CF：{exactAmount(point.investingCf)}</div>
      <strong>フリーCF：{exactAmount(point.amount)}</strong>
    </Box>
  );
}

export function FreeCashFlowChart({
  trend,
  deferred = false,
}: {
  trend: FreeCashFlowTrend;
  // trueの間は、グラフと同じ大きさの枠だけを置いてグラフを描かない。見えないグラフを描く処理を、呼び出し元が後回しにするために使う
  deferred?: boolean;
}) {
  const [chartElement, { width: chartWidth }] = useChartSize<HTMLDivElement>(
    trend.renderable,
  );
  const compactLabels = chartWidth > 0 && chartWidth < 470;
  const rows: Row[] = trend.points.map((point) => ({
    ...point,
    amountMillions: point.amount == null ? null : point.amount / MILLION,
    periodLabel: point.fiscalYearEndDate
      ? `${point.year}/${Number(point.fiscalYearEndDate.slice(5, 7))}`
      : String(point.year),
  }));
  const tickFontSize = periodTickFontSize(
    rows.map((point) => point.periodLabel),
    chartWidth,
  );
  const values = rows.flatMap((point) =>
    point.amountMillions == null ? [] : [point.amountMillions],
  );
  const maximum = Math.max(0, ...values);
  const minimum = Math.min(0, ...values);
  const domain: [number, number] =
    maximum === 0 && minimum === 0
      ? [0, 1]
      : [-paddedBound(-minimum), paddedBound(maximum)];
  const compactPositions = compactAmountPositions(
    rows.map((point) => point.amount ?? null),
    domain,
    chartWidth,
  );
  const accessibleSummary = rows
    .map(
      (point) =>
        `${point.year}年：${
          point.amount == null ? 'データなし' : exactAmount(point.amount)
        }`,
    )
    .join('、');

  return (
    <Box
      component="section"
      aria-label={`フリーキャッシュフローの過去5年の推移。${accessibleSummary}`}
      sx={{
        height: 400,
        width: '100%',
        textAlign: 'left',
        fontFamily: 'Roboto, Helvetica, Arial, sans-serif',
        color: 'rgba(0, 0, 0, 0.87)',
      }}
    >
      <Stack
        direction="row"
        sx={{
          alignItems: 'baseline',
          gap: 1,
        }}
      >
        <Typography
          component="h6"
          sx={{
            letterSpacing: 'inherit',
            fontFamily: 'inherit',
            fontSize: 16,
            fontWeight: 400,
            lineHeight: 1.4,
            color: '#666',
          }}
        >
          フリーCF（過去5年）
        </Typography>
        {trend.renderable && (
          <Typography
            component="span"
            sx={{
              letterSpacing: 'inherit',
              fontFamily: 'inherit',
              fontSize: 12,
              lineHeight: 1.66,
              color: '#666',
            }}
          >
            百万円
          </Typography>
        )}
      </Stack>
      {trend.renderable ? (
        <>
          <Box
            ref={chartElement}
            sx={{
              mt: 1,
              height: CHART_HEIGHT,
            }}
          >
            {!deferred && chartWidth > 0 && (
              <BarChart
                data={rows}
                width={chartWidth}
                height={CHART_HEIGHT}
                // recharts 3は既定でグラフをTabで止まる要素にし、左右キーでツールチップを動かす。recharts 2と同じく、キーボードでは操作しない
                accessibilityLayer={false}
                margin={{
                  top: compactLabels ? COMPACT_TOP_MARGIN : 25,
                  right: 4,
                  bottom: 0,
                  left: 4,
                }}
              >
                <XAxis
                  dataKey="periodLabel"
                  interval={0}
                  tickLine={false}
                  tick={{ fontSize: tickFontSize }}
                />
                <YAxis hide width={0} domain={domain} />
                <ReferenceLine
                  y={0}
                  stroke="#8f9bad"
                  zIndex={inDeclarationOrder}
                />
                {rows
                  .filter((point) => point.amount == null)
                  .map((point) => (
                    <ReferenceDot
                      key={point.year}
                      x={point.periodLabel}
                      y={0}
                      r={0}
                      label={{
                        value: 'データなし',
                        position: 'top',
                        fill: '#687587',
                        fontSize: 10,
                        zIndex: inDeclarationOrder,
                      }}
                      zIndex={inDeclarationOrder}
                    />
                  ))}
                <Tooltip cursor={false} content={<PointTooltip />} />
                <Bar
                  dataKey="amountMillions"
                  barSize={32}
                  minPointSize={3}
                  isAnimationActive={false}
                  zIndex={inDeclarationOrder}
                >
                  <LabelList
                    dataKey="year"
                    zIndex={inDeclarationOrder}
                    content={
                      <ValueLabel
                        rows={rows}
                        compact={compactLabels}
                        compactPositions={compactPositions}
                      />
                    }
                  />
                  {rows.map((point) => (
                    <Cell
                      key={point.year}
                      fill={
                        point.amount == null
                          ? 'transparent'
                          : point.amount < 0
                            ? colorByRole.cashDecrease
                            : colorByRole.cashIncrease
                      }
                    />
                  ))}
                </Bar>
              </BarChart>
            )}
          </Box>
          {trend.note && (
            <Typography
              component="div"
              sx={{
                letterSpacing: 'inherit',
                fontFamily: 'inherit',
                color: 'rgba(0, 0, 0, 0.6)',
                fontSize: 12,
                lineHeight: 1.2,
              }}
            >
              {trend.note}
            </Typography>
          )}
        </>
      ) : (
        <Stack
          sx={{
            height: 335,
            alignItems: 'center',
            justifyContent: 'center',
          }}
        >
          <Typography
            component="span"
            sx={{
              letterSpacing: 'inherit',
              fontFamily: 'inherit',
              color: 'rgba(0, 0, 0, 0.6)',
              fontSize: 16,
              lineHeight: 1.5,
            }}
          >
            {trend.note ?? '過去5年のデータがありません'}
          </Typography>
        </Stack>
      )}
    </Box>
  );
}

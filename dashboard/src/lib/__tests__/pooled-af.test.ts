import { describe, expect, it } from 'vitest';
import { chromOrdinal, parsePooledAF } from '@/lib/pooled-af';

const HEADER = 'CHROM\tPOS\tREF\tALT\tAC\tAN\tAF';

function invariant(result: ReturnType<typeof parsePooledAF>, name: string) {
  return result.invariants.find((i) => i.name === name);
}

describe('parsePooledAF', () => {
  it('parses a clean 7-column aggregate file', () => {
    const text = [HEADER, 'chr1\t1000\tA\tG\t5\t120\t0.0417', 'chrX\t500\tA\tC\t2\t120\t0.0167'].join(
      '\n',
    );
    const result = parsePooledAF(text, 'pooled_af.tsv');
    expect(result.errors).toEqual([]);
    expect(result.rowCount).toBe(2);
    expect(result.variants).toHaveLength(2);
    expect(result.variants[0]).toMatchObject({ chrom: 'chr1', pos: 1000, ac: 5, an: 120 });
    expect(invariant(result, 'schema-ok')?.ok).toBe(true);
    expect(invariant(result, 'no-sample-ids')?.ok).toBe(true);
  });

  it('rejects a header carrying a per-sample genotype column and renders no rows', () => {
    const text = [`${HEADER}\tHG00096`, 'chr1\t1000\tA\tG\t5\t120\t0.0417\t0/1'].join('\n');
    const result = parsePooledAF(text, 'leaky.tsv');
    expect(result.errors.length).toBeGreaterThan(0);
    expect(result.variants).toEqual([]);
    expect(invariant(result, 'no-sample-ids')?.ok).toBe(false);
    expect(result.errors.some((e) => e.includes('HG00096'))).toBe(true);
  });

  it('rejects several sample-ID header shapes', () => {
    for (const leak of ['NA12878', 'SAMPLE1', 'FORMAT', 'GT', 'genotype']) {
      const result = parsePooledAF(`${HEADER}\t${leak}`, 'x.tsv');
      expect(invariant(result, 'no-sample-ids')?.ok, leak).toBe(false);
    }
  });

  it('rejects a file whose header does not match the schema', () => {
    const text = ['CHROM\tPOS\tREF\tALT\tAC\tAN', 'chr1\t1000\tA\tG\t5\t120'].join('\n');
    const result = parsePooledAF(text, 'wrong.tsv');
    expect(invariant(result, 'schema-ok')?.ok).toBe(false);
    expect(result.variants).toEqual([]);
  });

  it('rejects a row with the wrong column count', () => {
    const text = [HEADER, 'chr1\t1000\tA\tG\t5\t120'].join('\n'); // 6 cols, missing AF
    const result = parsePooledAF(text, 'short.tsv');
    expect(result.errors.length).toBeGreaterThan(0);
    expect(result.variants).toEqual([]);
  });

  it('rejects out-of-range AF', () => {
    const text = [HEADER, 'chr1\t1000\tA\tG\t5\t120\t1.5'].join('\n');
    const result = parsePooledAF(text, 'range.tsv');
    expect(result.errors.some((e) => e.includes('out of expected range'))).toBe(true);
    expect(result.variants).toEqual([]);
  });

  it('rejects a non-numeric count', () => {
    const text = [HEADER, 'chr1\t1000\tA\tG\tHG00096\t120\t0.04'].join('\n');
    const result = parsePooledAF(text, 'nonnum.tsv');
    expect(result.errors.some((e) => e.includes('non-numeric'))).toBe(true);
  });

  it('rejects an empty file', () => {
    const result = parsePooledAF('', 'empty.tsv');
    expect(result.errors).toContain('File is empty');
    expect(invariant(result, 'schema-ok')?.ok).toBe(false);
  });

  it('enforces the row-count size bound', () => {
    const rows = Array.from({ length: 200_001 }, () => 'chr1\t1\tA\tG\t1\t120\t0.008');
    const text = [HEADER, ...rows].join('\n');
    const result = parsePooledAF(text, 'huge.tsv');
    expect(invariant(result, 'size-bound')?.ok).toBe(false);
    expect(result.variants).toEqual([]);
  });
});

describe('chromOrdinal', () => {
  it('maps autosomes and sex/mito chromosomes to a stable order', () => {
    expect(chromOrdinal('chr1')).toBe(1);
    expect(chromOrdinal('7')).toBe(7);
    expect(chromOrdinal('chrX')).toBe(23);
    expect(chromOrdinal('Y')).toBe(24);
    expect(chromOrdinal('MT')).toBe(25);
    expect(chromOrdinal('chrM')).toBe(25);
    expect(chromOrdinal('scaffold_9')).toBe(100);
  });
});

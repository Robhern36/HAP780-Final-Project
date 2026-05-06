# Classifying Inpatient Hospitalization Using Healthcare Insurance Claims Data

**HAP 780: Data Mining in Health Care | George Mason University | Spring 2026**

**Authors:** Roberto Vicente Hernandez, Marie Esther B. Congo, Damon Terzaghi

**Instructor:** Dr. Abdul Hafeez

## Overview

This project uses the TestClaims healthcare insurance claims dataset to classify patients with inpatient hospitalization. Five classification models were built and compared using patient-level features engineered from demographics, Elixhauser comorbidity indicators, utilization metrics, and medication counts.

## Repository Contents

| File | Description |
|------|-------------|
| `HAP780_Group_Project_Python_Data_Analysis.ipynb` | Python classification models (Logistic Regression, Decision Trees, Naive Bayes, Random Forest, XGBoost) |
| `HAP780_Group_Project_SQL_testing.ipynb` | SQL preprocessing translated to Colab environment |
| `final_project_cleaning (1).sql` | SQL Server preprocessing pipeline with temporal sliding windows |
| `final_project_temporal_flat_file_fixed_race.zip` | Processed dataset used for modeling (compressed CSV) |

## Dataset

- **Source:** TestClaims dataset (HAP 780 course repository)
- **Size:** 12,132,103 claim records across 145,929 unique patients
- **Outcome:** Inpatient hospitalization (plcsrvc = 20, los > 0)
- **Tables used:** claims, members, diagnoses, procedures, drugcount

## Methods

- SQL Server for multi-table joins and feature engineering
- Temporal sliding window approach (6-month observation periods)
- 29 Elixhauser comorbidity binary indicators
- 80/20 stratified train-test split
- Models: Logistic Regression, Decision Trees, Naive Bayes, Random Forest, XGBoost

## Results

| Model | Accuracy | AUC |
|-------|----------|-----|
| XGBoost | 0.918 | 0.963 |
| Random Forest | 0.916 | 0.959 |
| Logistic Regression | 0.899 | 0.942 |
| Decision Tree | 0.894 | 0.926 |
| Naive Bayes | 0.833 | 0.863 |

## How to Run

1. Download `final_project_temporal_flat_file_fixed_race.zip` and unzip
2. Open `HAP780_Group_Project_Python_Data_Analysis.ipynb` in Google Colab
3. Update the `base_path` variable to point to your data location
4. Run all cells

## Tools

Python (pandas, scikit-learn, XGBoost, matplotlib), SQL Server, Google Colab, Weka 3.8

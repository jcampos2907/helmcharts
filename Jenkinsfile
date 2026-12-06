pipeline {
  // Runs on nacho-3 (Hetzner amd64 VM, Jenkins SSH agent over the tailnet), which has
  // helm and git installed on the host: no build pod or image pull secret needed.
  agent { label 'nacho-3' }

  options {
    disableConcurrentBuilds()
    buildDiscarder(logRotator(numToKeepStr: '20'))
    timeout(time: 20, unit: 'MINUTES')
  }

  environment {
    CHARTS_REPO_OWNER  = "jcampos2907"
    CHARTS_REPO_NAME   = "jcampos2907.github.io"
    CHARTS_REPO_BRANCH = "main"
  }

  stages {
    stage('Checkout') {
      steps {
        retry(3) {
          checkout scm
        }
      }
    }

    stage('Package Helm charts') {
      steps {
        sh '''#!/bin/bash
          set -euo pipefail

          helm version
          rm -rf dist && mkdir -p dist

          find . -mindepth 2 -maxdepth 5 -name Chart.yaml -not -path "./dist/*" -print | while read -r chart; do
            chart_dir=$(dirname "$chart")
            echo "==> Packaging chart at $chart_dir"
            helm lint "$chart_dir"
            helm template "$chart_dir" > /dev/null
            helm package "$chart_dir" --destination dist
          done

          echo "Packaged charts:"
          ls -l dist
        '''
      }
    }

    stage('Publish to githubPages repo') {
      when { branch 'main' }
      steps {
        withCredentials([usernamePassword(
          credentialsId: 'github-pat',
          usernameVariable: 'GH_USER',
          passwordVariable: 'GH_PAT'
        )]) {
          sh '''#!/bin/bash
            set -euo pipefail

            rm -rf gh-pages-repo
            git clone "https://${GH_USER}:${GH_PAT}@github.com/${CHARTS_REPO_OWNER}/${CHARTS_REPO_NAME}.git" gh-pages-repo
            cd gh-pages-repo
            git config user.name  "jenkins"
            git config user.email "jenkins@local"

            mkdir -p charts
            conflicts=0
            for pkg in ../dist/*.tgz; do
              name=$(basename "$pkg")
              if [ -e "charts/$name" ]; then
                cmp_dir=$(mktemp -d)
                mkdir -p "$cmp_dir/published" "$cmp_dir/built"
                tar -xzf "charts/$name" -C "$cmp_dir/published"
                tar -xzf "$pkg" -C "$cmp_dir/built"
                if diff -r "$cmp_dir/published" "$cmp_dir/built" > /dev/null; then
                  echo "$name is already published and unchanged: skipped"
                else
                  echo "ERROR: $name is already published with different content; bump the chart version" >&2
                  conflicts=1
                fi
                rm -rf "$cmp_dir"
              else
                cp -n "$pkg" charts/
                echo "$name will be published"
              fi
            done
            if [ "$conflicts" -ne 0 ]; then
              echo "Refusing to overwrite published chart versions" >&2
              exit 1
            fi

            if [ -f charts/index.yaml ]; then
              helm repo index charts --url "https://${CHARTS_REPO_OWNER}.github.io/charts" --merge charts/index.yaml
            else
              helm repo index charts --url "https://${CHARTS_REPO_OWNER}.github.io/charts"
            fi

            git add charts
            git commit -m "Update Helm charts from ${JOB_NAME}@${BUILD_NUMBER}" || echo "No changes to commit"
            git push origin ${CHARTS_REPO_BRANCH}
          '''
        }
      }
    }
  }

  post {
    always {
      sh 'rm -rf gh-pages-repo dist'
    }
  }
}
